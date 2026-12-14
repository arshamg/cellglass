"""Time the production view's event path through a real Metal presentation."""
from pathlib import Path
import json,os,subprocess,statistics,sys
base=Path('.work').resolve()
home=base/'window-home'
home.mkdir(exist_ok=True)
mode='queued' if os.getenv('QUEUE_DRAGS')=='1' else 'pan'
drags=int(os.getenv('DRAGS','11'))
for n in list(map(int,sys.argv[1:])) or (100000,1000000,10000000):
    name=f'scale{n}.h5ad'
    msg=subprocess.check_output(['.build/launch',str(base/'fixtures'/name)],
        env=dict(os.environ,CFFIXED_USER_HOME=str(home),DRAGS=str(drags)),timeout=10+drags)
    info=json.loads(msg)
    info.update(file=name,reader='Cellglass')
    rows=info['trials']
    assert len(rows)==drags and all(t['n']==n and t['drag_ms']>=t['release_ms']>0 for t in rows)
    (base/(mode+'-glass-'+Path(name).stem+'.json')).write_text(json.dumps(info,indent=2)+'\n')
    print(name, 'median ms',statistics.median(t['drag_ms'] for t in rows),'submit',
          statistics.median(t['submit_ms'] for t in rows),[round(t['drag_ms'],1) for t in rows],flush=True)
