"""Re-encode the bundled excerpt and deterministic 1M stress file using AnnData defaults."""
from pathlib import Path
import anndata as ad
import numpy as np
import pandas as pd
import scipy.sparse as sp
root=Path('.work/fixtures')

def save(a, stem):
    for v in (2,3):
        with ad.settings.override(zarr_write_format=v):
            dst=root/f'{stem}-v{v}.zarr'
            a.write_zarr(dst)
            print(dst,flush=True)

def linked():
    a=ad.read_h5ad(root/'scale100000.h5ad')
    rng=np.random.default_rng(388)
    # Synthetic, deterministic links and paired layouts. No study data.
    for axis,n,k in [('obsp',a.n_obs,12),('varp',a.n_vars,15)]:
        count=n*k
        m=sp.csr_matrix((rng.normal(size=count).astype('f4'),rng.integers(0,n,size=count,dtype='i4'),
                         np.arange(n+1,dtype='i4')*k),shape=(n,n))
        m.sum_duplicates()
        getattr(a,axis)['links']=m
        getattr(a,axis)['other']=m.tocsc()
    a.varm['X_pca']=rng.normal(size=(a.n_vars,3)).astype('f4')
    a.var['class']=pd.Categorical([f'class {i%6}' for i in range(a.n_vars)])
    a.var['value']=np.arange(a.n_vars,dtype='f4')-100
    a.varp['dense']=np.arange(a.n_vars**2,dtype='f4').reshape(a.n_vars,a.n_vars)
    a.layers['other']=a.X.tocsr()*3
    a.write_h5ad(root/'linked.h5ad',compression='gzip')
    save(a,'linked')

if __name__=='__main__':
    linked()
    save(ad.read_h5ad('Resources/Heart.h5ad'),'excerpt')
    save(ad.read_h5ad(root/'scale1000000.h5ad'),'million')
