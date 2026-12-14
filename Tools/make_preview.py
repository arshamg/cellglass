"""Reproduce the bundled viewer excerpt from the published heart atlas.
Build-time only. Input is the original CELLxGENE release, never a user dataset.
"""
import hashlib
import sys
from pathlib import Path
import numpy as np
import h5py
from scipy import sparse
import pandas as pd
import anndata as ad

SOURCE = 'https://datasets.cellxgene.cziscience.com/49312f8c-a75a-4672-9c8a-9078acd35bdb.h5ad'
CITATION = 'Litviňuková et al., Cells of the adult human heart, Nature 588 (2020). https://doi.org/10.1038/s41586-020-2797-4'
path = Path(sys.argv[1])
assert path.stat().st_size == 2953098273
with path.open('rb') as source:
    assert hashlib.file_digest(source, 'sha256').hexdigest() == 'e0489ee764d2e5430dc26320afe4feeb4b92e5287c0fe05124b3cc4631871230'
f = h5py.File(path, 'r')
n = len(f['obsm/X_umap'])
assert n == 486134
def unpack(key):
    group = f[key]
    if isinstance(group, h5py.Dataset):
        return group.asstr()[:] if group.dtype.kind in 'SO' else group[:]
    return pd.Categorical.from_codes(group['codes'][:], group['categories'].asstr()[:])

obs = pd.DataFrame(index=pd.Index([str(i + 1) for i in range(n)], name='_index'))
for name in ['cell_type', 'cell_states', 'tissue', 'assay', 'suspension_type', 'n_genes', 'n_counts']:
    key = 'obs/' + name
    if key in f:
        obs[name] = unpack(key)
symbols = unpack('var/feature_name')
names = 'ACTB GAPDH VIM TTN TNNT2 MYH6 MYH7 TNNI3 DES PLN RYR2 COL1A1 COL3A1 DCN LUM PECAM1 VWF KDR TAGLN CNN1 RGS5 CD74 LYVE1 NPPA'.split()
cols = [list(symbols).index(s) for s in names]
var = pd.DataFrame({'feature_name': names}, index=pd.Index(unpack('var/_index')[cols], name='_index'))
x = f['X']
ptr = x['indptr'][:]
assert x.attrs['encoding-type'] == 'csr_matrix'
parts = []
for lo in range(0,n,8192):
    hi = min(n,lo+8192)
    sel = slice(ptr[lo],ptr[hi])
    m = sparse.csr_matrix((x['data'][sel], x['indices'][sel], ptr[lo:hi+1]-ptr[lo]),shape=(hi-lo,len(symbols)))
    parts.append(m[:,cols])
a = ad.AnnData(X=sparse.vstack(parts, format='csc'), obs=obs, var=var,
               obsm={'X_umap':f['obsm/X_umap'][:], 'X_pca':f['obsm/X_pca'][:,:3]},
               uns={'source':SOURCE, 'citation':CITATION, 'license':'CC BY 4.0', 'excerpt':'All cells, 24 features from X, two UMAP and three PCA axes, selected annotations. Sequential IDs.'})
a.write_h5ad('Resources/Heart.h5ad',compression='gzip',compression_opts=2)
print(a)
