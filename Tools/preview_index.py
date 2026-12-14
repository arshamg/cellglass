"""Index published UMAP and cell-type chunks via bounded HTTPS range reads.
No matrix values are needed. This build-time tool reads only metadata and the
short list of category names. Network previews go directly to the publisher.
"""
import argparse,io,http.client,json,time,math
from pathlib import Path
from urllib.parse import urlsplit
from concurrent.futures import ProcessPoolExecutor
import h5py

ROOT=Path(__file__).resolve().parent.parent
cache=ROOT/'.work/preview-index'
catalog=json.loads((ROOT/'Resources/Catalog.json').read_text())
cache.mkdir(exist_ok=True,parents=True)

class Ranges(io.RawIOBase):
    page=32768
    def __init__(self,item):
        url=urlsplit(item['url'])
        assert url.scheme=='https' and url.hostname=='datasets.cellxgene.cziscience.com'
        self.host=url.hostname
        self.key=url.path
        self.size=item['bytes']
        self.pos=0
        self.pages={}
        self.etag=None
        self.calls=0
        self.total=0
        self.conn=None
    def tell(self): return self.pos
    def seek(self,offset,whence=0):
        self.pos=offset+[0,self.pos,self.size][whence]
        assert 0<=self.pos<=self.size
        return self.pos
    def fetch(self,start):
        end=min(self.size,start+self.page)-1
        for attempt in range(4):
            try:
                if self.conn is None: self.conn=http.client.HTTPSConnection(self.host,timeout=18)
                self.conn.request('GET',self.key,headers={'Range':f'bytes={start}-{end}','Accept-Encoding':'identity'})
                resp=self.conn.getresponse()
                assert resp.status==206 and resp.getheader('Content-Range')==f'bytes {start}-{end}/{self.size}',(resp.status,resp.getheader('Content-Range'))
                tag=resp.getheader('ETag')
                assert tag and (self.etag is None or self.etag==tag)
                self.etag=tag
                data=resp.read(self.page+1)
                self.calls+=1
                self.total+=len(data)
                assert len(data)==end-start+1 and self.calls<400
                return data
            except Exception:
                if self.conn:self.conn.close()
                self.conn=None
                if attempt==3: raise
                time.sleep(1+attempt)
    def readinto(self,b):
        rest=min(len(b),self.size-self.pos)
        done=0
        while done<rest:
            start=(self.pos//self.page)*self.page
            if start not in self.pages:self.pages[start]=self.fetch(start)
            part=self.pages[start]
            i=self.pos-start
            n=min(rest-done,len(part)-i)
            assert n>0
            b[done:done+n]=part[i:i+n]
            done+=n
            self.pos+=n
        return done
    def close(self):
        if self.conn:self.conn.close()
        super().close()

def describe(ds):
    assert ds.dtype.str in ('|i1','<i2','<i4','<i8','<f4','<f8'),ds.dtype
    assert not ds.shuffle and not ds.fletcher32 and ds.compression in ('gzip',None)
    d=dict(shape=list(ds.shape),block=list(ds.chunks or ds.shape),dtype=ds.dtype.str,zlib=ds.compression=='gzip')
    tiles=[]
    if ds.chunks:
        n=ds.id.get_num_chunks()
        assert n==math.prod(math.ceil(s/b) for s,b in zip(ds.shape,ds.chunks))
        for i in range(n):
            a=ds.id.get_chunk_info(i)
            assert a.filter_mask==0
            tiles.append([a.byte_offset,a.size,*[p//s for p,s in zip(a.chunk_offset,ds.chunks)]])
    else:
        tiles.append([ds.id.get_offset(),ds.id.get_storage_size(),*[0]*ds.ndim])
    d['tiles']=tiles
    return d

def spans(fields):
    ranges=[]
    for start,size,*_ in sorted(t for field in fields.values() for t in field['tiles']):
        if not ranges or start>ranges[-1][1]+8192 or start+size-ranges[-1][0]>4194304:
            ranges.append([start,start+size])
        else:ranges[-1][1]=start+size
    return ranges

def make(i):
    item=catalog[i]
    dest=cache/(item['id']+'.json')
    if dest.exists():
        data=json.loads(dest.read_text())
        if data['url']==item['url']:return data
    start=time.time()
    with Ranges(item) as stream,h5py.File(stream,'r') as f:
        nodes={}
        xy=f['obsm/X_umap']
        assert xy.shape==(item['cells'],2),xy.shape
        nodes['obsm/X_umap']=describe(xy)
        for field in ['cell_type','tissue','assay']:
            key='obs/'+field
            if key not in f or not isinstance(f[key],h5py.Group): continue
            g=f[key]
            arr=describe(g['codes'])
            if field!='cell_type' and len(spans({key:arr}))>4: continue
            arr['labels']=g['categories'].asstr()[:].tolist()
            if len(arr['labels'])<2 and field!='cell_type': continue
            nodes[key+'/codes']=arr
        assert 'obs/cell_type/codes' in nodes
        ranges=spans(nodes)
        d=dict(id=item['id'],url=item['url'],etag=stream.etag,arrays=nodes,ranges=ranges,bytes=sum(b-a for a,b in ranges))
        print(i,item['name'],len(nodes),'fields,',len(ranges),'spans,',d['bytes'],'bytes, metadata calls',stream.calls,round(time.time()-start,2),'s',flush=True)
    dest.write_text(json.dumps(d,separators=(',',':')))
    return d

def attempt(i):
    try:return make(i)
    except Exception as e:
        print('skip',i,catalog[i]['name'],repr(e),flush=True)
        return None

if __name__=='__main__':
    ap=argparse.ArgumentParser()
    ap.add_argument('ids',nargs='*',type=int)
    args=ap.parse_args()
    with ProcessPoolExecutor(max_workers=3) as pool:
        records=[x for x in pool.map(attempt,args.ids or range(len(catalog))) if x]
    if not args.ids:
        assert len(records)==len(catalog),len(records)
        (ROOT/'Resources/Previews.json').write_text(json.dumps(records,separators=(',',':'),ensure_ascii=False)+'\n')
