"""Launch a fresh native app process for every sample, record first drawable presentation."""
from pathlib import Path
import json,os,subprocess,time,statistics,sys
base=Path('.work').resolve()
home=base/'window-home'
home.mkdir(exist_ok=True)
for name in sys.argv[1:] or ['scale100000.h5ad','scale1000000.h5ad','scale10000000.h5ad']:
    n=486134 if name=='atlas.h5ad' else int(name[5:-5])
    rows=[]
    for _ in range(int(os.getenv('REPEATS','5'))):
        start=time.perf_counter_ns()
        proc=subprocess.Popen(['.build/launch',str(base/'fixtures'/name)],stdout=subprocess.PIPE,
                              env=dict(os.environ,CFFIXED_USER_HOME=str(home)))
        try:
            msg=proc.communicate(timeout=15)[0]
            elapsed=(time.perf_counter_ns()-start)/1e6
        except subprocess.TimeoutExpired:
            proc.terminate(); proc.wait(timeout=5); raise
        assert proc.returncode==0,(proc.returncode,msg)
        d=json.loads(msg)
        assert d['n']==n and d['main_ms']>=d['open_ms']>0
        d['launch_and_quit_ms']=elapsed
        rows.append(d)
        print(name,d,flush=True)
    info=dict(reader="Cellglass",file=name,trials=rows)
    (base/('window-glass-'+Path(name).stem+'.json')).write_text(json.dumps(info,indent=2)+'\n')
    print(name,'median',statistics.median(d['main_ms'] for d in rows))
