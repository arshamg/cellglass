"""In-process, full-data AnnZarro reader baseline. No HTTP, Electron or render cost."""
import argparse
from importlib.metadata import version
import time, json, hashlib, os, resource
from pathlib import Path
from statistics import median
import numpy as np
from annzarro.core.h5ad_reader import h5adReader

def crc(arr):
    import zlib
    return zlib.crc32(np.asarray(arr,dtype='<f4').reshape(-1).tobytes())

def run(file,repeats):
    path=str(Path(file).resolve(strict=True))
    reader=h5adReader
    if path.endswith('.zarr'):
        from annzarro.core.zarr_reader import ZarrReader
        reader=ZarrReader
    def trial(j):
        t0=time.perf_counter()
        r=reader()
        info=r.get_metadata(path)
        xy=r.get_obsm_varm('cells','X_umap',path)
        codes,categories=r.get_obs_var_codes('cells',path,'cell_type')
        t1=time.perf_counter()
        gene=r.get_X(path,col_indices=[0])
        t2=time.perf_counter()
        again=r.get_X(path,col_indices=[0])
        t3=time.perf_counter()
        assert xy.shape[0]==len(codes)==gene.size==again.size
        assert np.array_equal(gene,again,equal_nan=True)
        result=dict(map_ms=1000*(t1-t0),column_ms=1000*(t2-t1),repeat_ms=1000*(t3-t2))
        if j==0: result.update(points=len(codes),checksums=[crc(xy),crc(codes),crc(gene)])
        return result
    rows=[]
    for j in range(repeats):
        rows.append(trial(j))
        print(Path(file).name,j,rows[-1],flush=True)
    return dict(file=Path(file).name,reader='annzarro '+version('annzarro'),checksums=rows[0]['checksums'],
                points=rows[0]['points'],median={k:median(t[k] for t in rows) for k in ['map_ms','column_ms','repeat_ms']},
                trials=rows,peak_process_bytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss)

if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('file');p.add_argument('repeats',type=int)
    a=p.parse_args(); d=run(a.file,a.repeats)
    Path('.work/ann-'+('preview' if a.file=='Resources/Heart.h5ad' else Path(a.file).stem)+'.json').write_text(json.dumps(d,indent=2)+'\n')
