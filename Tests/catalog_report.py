"""Summarize a successful run of the 52 full-coordinate preview tests."""
import json,re
from pathlib import Path

data=json.loads(Path("Resources/Catalog.json").read_text())
plans={p['id']:p for p in json.loads(Path("Resources/Previews.json").read_text())}
rows=Path(".work/previews.log").read_text().splitlines()
checks=[]
for i,d in enumerate(data):
    line=next(r for r in rows if r.startswith(f"{i} {d['series']} {d['name']} "))
    cells,size,xy,codes=map(int,re.search(r" (\d+) (\d+) \[(\d+), (\d+)\]$",line).groups())
    assert d["cells"]==cells and plans[d["id"]]["bytes"]==size
    checks.append(dict(id=d["id"],collection=d["series"],dataset=d["name"],cells=cells,bytes=size,
                       xy_crc32=xy,cell_type_crc32=codes))
total=sum(d["bytes"] for d in checks)
assert f"Preview bytes {total}" in rows and rows[-1]=="PASS"
report=dict(count=len(checks),source="Resources/Catalog.json",preview_bytes=total,
            rows_including_overlaps=sum(d["cells"] for d in checks),checks=checks)
Path("Docs").mkdir(exist_ok=True)
Path("Docs/catalog-checks.json").write_text(json.dumps(report,indent=2,ensure_ascii=False)+"\n")
print("Verified",report["count"],"maps,",total,"bytes,",report["rows_including_overlaps"],"rows including overlaps")
