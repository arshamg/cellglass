"""Run both production readers on every file, alternating who goes first."""
import contextlib, io, json, os, subprocess, sys
from pathlib import Path
from statistics import median
from importlib.metadata import version
from ann_reference import run

fields=['map_ms','column_ms','repeat_ms']
home=Path('.work/paired-home').resolve()
home.mkdir(exist_ok=True)
with subprocess.Popen(['.build/paired'],env=dict(os.environ,CFFIXED_USER_HOME=str(home)),
                      stdout=subprocess.PIPE,stdin=subprocess.PIPE,text=True,bufsize=1) as child:
    def native(path):
        child.stdin.write(str(path)+'\n')
        child.stdin.flush()
        return json.loads(child.stdout.readline())
    def reference(path):
        with contextlib.redirect_stdout(io.StringIO()):
            return run(str(path),1)['trials'][0]
    try:
        for file in sys.argv[1:]:
            path=Path(file)
            name='preview' if path==Path('Resources/Heart.h5ad') else path.stem
            trials=[]
            # A warm-up pair and a balanced number of timed pairs.
            count=4 if name=='heart' else 8
            for i in range(-1,count):
                if i%2==0:
                    a=native(path)
                    b=reference(path)
                else:
                    b=reference(path)
                    a=native(path)
                assert a['checksums']==b['checksums'] and a['points']==b['points']
                trial=dict(first='cellglass' if i%2==0 else 'annzarro',cellglass=a,annzarro=b)
                if i<0:
                    warmup=trial
                else:
                    trials.append(trial)
            comparison={k:[median(t[reader][k] for t in trials) for reader in ['cellglass','annzarro']] for k in fields}
            row=dict(file=path.name,version=version('annzarro'),warmup=warmup,trials=trials,medians=comparison)
            Path('.work/paired-'+name+'.json').write_text(json.dumps(row,indent=2)+'\n')
            print(name,comparison,flush=True)
    finally:
        child.stdin.close()
        child.wait(timeout=10)
        assert child.returncode==0
