"""Check the app's selection and group summary CSVs independently."""
import csv
import anndata as ad
import numpy as np

with open('.work/selected.csv') as fp:
    selected=list(csv.DictReader(fp))
assert len(selected)==1 and selected[0]['cell_id']=='id1' and float(selected[0]['value'])==42
atlas=ad.read_h5ad("Resources/Heart.h5ad")
names=list(atlas.var['feature_name'])
with open('.work/summary.csv') as fp:
    rows=list(csv.DictReader(fp))
assert len(rows)==135
for row in rows:
    group=row['group']
    if group!='regular ventricular cardiac myocyte':
        assert row['mean']==row['nonzero_fraction']=='' and row['finite_measurements']=='0'
        continue
    a=atlas.X[:,names.index(row['gene'])].toarray().ravel()[atlas.obs['cell_type'].values==group].astype('f8')
    assert len(a)==int(row['finite_measurements'])
    assert abs(np.mean(a)-float(row['mean']))<1.e-10
    assert abs(np.mean(a!=0)-float(row['nonzero_fraction']))<1.e-10
print('Verified selected cell ID, value and',len(rows),'summary rows')
