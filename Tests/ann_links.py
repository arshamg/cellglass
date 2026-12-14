"""Time full focused rows in the released AnnZarro readers, in process."""
from pathlib import Path
from importlib.metadata import version
from statistics import median
from time import perf_counter_ns
from ann_reference import h5adReader,crc
from annzarro.core.zarr_reader import ZarrReader
import json
import numpy as np

for file in ('linked.h5ad','linked-v2.zarr','linked-v3.zarr'):
    path=str(Path('.work/fixtures',file).resolve(strict=True))
    reader=ZarrReader if file.endswith('.zarr') else h5adReader
    r=reader()
    r.get_metadata(path)
    results={}
    for name,fn,length in [
        ('obsp',lambda i:r.get_obsp_varp('links','cells',path,row_indices=[i]),100000),
        ('varp',lambda i:r.get_obsp_varp('links','genes',path,row_indices=[i]),256),
        ('X',lambda i:r.get_X(path,row_indices=[i]),256),
        ('layers/other',lambda i:r.get_layer('other',path,row_indices=[i]),256),
    ]:
        times=[]
        checksums=[]
        for i in (0,7,63,39,42,93,155,201,251,14,108):
            start=perf_counter_ns()
            v=fn(i)
            times.append((perf_counter_ns()-start)/1e6)
            assert v.size==length
            checksums.append(crc(v))
        results[name]={'checksums':checksums,'median_ms':median(times),'times_ms':times}
        print(file,name,median(times),'ms',flush=True)
    out=dict(file=file,reader="annzarro "+version('annzarro'),slices=results)
    Path('.work/rows-ann-'+Path(file).stem+'.json').write_text(json.dumps(out,indent=2)+'\n')
