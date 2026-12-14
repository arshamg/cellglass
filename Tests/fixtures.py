"""Deterministic display test fixtures. No biological data, analysis, or training."""
import argparse
from pathlib import Path
import json
import h5py
import anndata as ad
import numpy as np
import pandas as pd
import scipy.sparse as sp

root=Path(__file__).resolve().parent.parent
out=root/'.work'/'fixtures'
out.mkdir(parents=True,exist_ok=True)
def write_small():
    x=np.array([[0,10,2,3],[0,42,7,1],[3,0,3,0],[2,66,2,4],[2,22,4,5],[2,3,2,99]],dtype=np.float32)
    for name,X in [('csr',sp.csr_matrix(x)),('csc',sp.csc_matrix(x)),('dense',x)]:
        a=ad.AnnData(X=X,obs=pd.DataFrame({'cell_type':pd.Categorical(['one','two','two',None,'one','one']), 'n_counts':np.arange(6,dtype=np.float64), 'empty':pd.Categorical([None]*6)},index=[f'id{i}' for i in range(len(x))]),var=pd.DataFrame({'feature_name':pd.Categorical(['α','BB','gamma','Z'])},index=['a','b','c','d']),obsm={'X_umap':np.array([[0,0],[1,1],[2,2],[1,3],[np.nan,1],[5,0]],np.float32), 'X_pca':np.arange(30,dtype=np.float32).reshape(6,5)})
        a.layers['other']=X*3
        a.write_h5ad(out/(name+'.h5ad'),compression="gzip")
        for v in [2,3]:
            with ad.settings.override(zarr_write_format=v):
                a.write_zarr(out/f'{name}{v}.zarr',chunks=(2,2) if name=='dense' else None)
    for ver in (2,3):
        with ad.settings.override(zarr_write_format=ver):
            ad.AnnData(sp.csr_matrix(x)).write_zarr(out/f'no_map{ver}.zarr')
    ad.AnnData(x).write_h5ad(out/'no_map.h5ad')
    ad.AnnData(x[:,0:1]).write_h5ad(out/'one_feature.h5ad')
    ad.AnnData().write_h5ad(out/'empty.h5ad')
    ad.AnnData(x,obs=pd.DataFrame({'n_counts':x[:,1],'n_genes':x[:,2]}, index=[f'id{i}' for i in range(len(x))])).write_h5ad(out/'numeric.h5ad')
    a=ad.AnnData(sp.csr_matrix(x),obsm={'X_umap':np.ones((6,2),np.float32)})
    a.write_h5ad(out/'corrupt.h5ad')
    with h5py.File(out/'corrupt.h5ad','r+') as f: f['X/indptr'][2]=-1

def scale(n):
    # Fixed layout across programs, including row names and sparse expression.
    # Write in bounded blocks even for 10 million rows.
    m=256
    rng=np.random.default_rng(44)
    path=out/f'scale{n}.h5ad'
    def tag(obj,t,v='0.2.0'):
        obj.attrs.update({'encoding-type':t,'encoding-version':v})
        return obj
    with h5py.File(path,'w') as f:
        tag(f,'anndata','0.1.0')
        for name in ['obsm','uns','layers','obsp','varp','varm']: tag(f.create_group(name),'dict','0.1.0')
        for name,size,fields in [('obs',n,['cell_type','sample']),('var',m,[])]:
            g=tag(f.create_group(name),'dataframe')
            g.attrs['_index']='_index'
            g.attrs['column-order']=np.array(fields,dtype=h5py.string_dtype())
            index=tag(g.create_dataset('_index',shape=(size,),dtype=h5py.string_dtype()),'string-array')
            for j in range(0,size,50000):
                index[j:j+50000]=[('cell_' if name=='obs' else 'G')+str(i) for i in range(j,min(size,j+50000))]
        labels={}
        for field,k in [('cell_type',16),('sample',8)]:
            g=tag(f['obs'].create_group(field),'categorical')
            g.attrs['ordered']=False
            tag(g.create_dataset('categories',data=np.array([f'{field}_{i}' for i in range(k)],dtype=h5py.string_dtype())),'string-array')
            labels[field]=tag(g.create_dataset('codes',shape=(n,),dtype='i1'),'array')
        umap=tag(f['obsm'].create_dataset('X_umap',shape=(n,2),dtype='f4'),'array')
        centers=rng.normal(0,3,(16,2)).astype('f4')
        for lo in range(0,n,100000):
            num=min(100000,n-lo)
            ids=rng.integers(0,16,num,dtype='i1')
            labels['cell_type'][lo:lo+num]=ids
            labels['sample'][lo:lo+num]=rng.integers(0,8,num,dtype='i1')
            umap[lo:lo+num]=centers[ids]+rng.standard_normal((num,2),dtype='f4')*.4
        g=tag(f.create_group('X'),'csc_matrix','0.1.0')
        g.attrs['shape']=[n,m]
        k=n//32
        g.create_dataset('indptr',data=np.arange(m+1,dtype='i8')*k)
        idx=g.create_dataset('indices',shape=(k*m,),dtype='i4')
        data=g.create_dataset('data',shape=(k*m,),dtype='f4')
        for col in range(m):
            idx[col*k:(col+1)*k]=np.arange(col%32,32*k,32,dtype='i4')
            data[col*k:(col+1)*k]=rng.random(k,dtype='f4')*4
    print(path,path.stat().st_size,flush=True)

if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--scale',nargs='*',type=int,default=[])
    args=p.parse_args()
    write_small()
    for size in args.scale: scale(size)
