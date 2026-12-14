"""Refresh the curated list from public, versioned CELLxGENE metadata."""
import json, pathlib, subprocess
root = pathlib.Path(__file__).resolve().parent.parent
ids = {
    '6f6d381a-7701-4781-935c-db10d30de293': 'Human Lung Cell Atlas',
    'b52eb423-5d0d-4645-b217-e1c6d38b2e72': 'Heart Cell Atlas',
    'e5f58829-1a66-40b5-a624-9046778e74f5': 'Tabula Sapiens',
    'af893e86-8e9f-41f1-a474-ef05359b1fb7': 'Human Retina Atlas',
}
items = []
for uid, series in ids.items():
    path = root / '.work' / (uid+'.json')
    if not path.exists():
        path.parent.mkdir(exist_ok=True)
        subprocess.run(['curl', '-fLsS', 'https://api.cellxgene.cziscience.com/curation/v1/collections/'+uid, '-o', path], check=True)
    data = json.loads(path.read_text())
    group = []
    for d in data['datasets']:
        if d['tombstone'] or not d['embeddings']: continue
        file = next(a for a in d['assets'] if a['filetype']=='H5AD')
        name = d['title'].replace('Tabula Sapiens - ', '').replace('_', ' ').split(' — ')[0].replace(' in human retina', '')
        if series=='Human Lung Cell Atlas': name = 'Core reference' if '(core)' in name else 'Full atlas'
        if name in ['All', 'All Cells']: name = 'All cells'
        assert file['url'].startswith('https://datasets.cellxgene.cziscience.com/') and file['url'].endswith('.h5ad')
        group.append(dict(id=d['dataset_id'],name=name,series=series,cells=d['cell_count'],features=d['feature_count'],bytes=file['filesize'],url=file['url'],page=data['collection_url'],doi=data['doi']))
    items.extend(sorted(group, key=lambda a:(a['name']!='All cells',a['bytes'])))
(root/'Resources/Catalog.json').write_text(json.dumps(items,indent=2,ensure_ascii=False)+'\n')
print(len(items), 'published atlases')
