"""Match Playwright's page-local drag marks to Chromium's compositor timings.
No trace payloads or browser state go into the public benchmark report.
"""
from pathlib import Path
from statistics import median
import json,sys

def pair(events, name):
    pending={}
    for e in events:
        if e['name']!=name: continue
        key=(e['pid'],e['tid'],str(e.get('id2', e.get('id',''))))
        if e['ph']=='b':
            pending[key]=e
        elif e['ph']=='e' and key in pending:
            yield pending.pop(key),e

def result(p):
    out=json.loads(p.read_text())
    prefix='trace-color' if p.stem.startswith('trace-color-') else 'trace'
    target='screen-color' if prefix=='trace-color' else 'screen'
    trace=p.with_name(prefix+'-'+out['file']+'.json')
    events=sorted(json.loads(trace.read_text())['traceEvents'],key=lambda e:e['ts'])
    start=[e for e in events if e['name']=='dragStarted']
    full=[e for e in events if e['name']=='fullDragState']
    assert len(out['trials'])==len(start)==len(full)
    events_by_type=list(pair(events,'EventLatency'))
    renders=list(pair(events,'SubmitCompositorFrameToPresentationCompositorFrame'))
    for i,(s,f,t) in enumerate(zip(start,full,out['trials'])):
        tm=s['ts']
        assert s['pid']==f['pid'] and abs((f['ts']-tm)/1000-(t['changed']-t['moved']))<1
        def get(kind):
            pairs=[(a,b) for a,b in events_by_type
                if a['pid']==s['pid'] and abs(a['ts']-tm)<150000 and
                a.get('args',{}).get('event_latency',{}).get('event_type')==kind]
            if len(pairs)!=1: return
            a,b=pairs[0]
            # Only a traced surface frame identifies an actual presentation.
            if 'surface_frame_trace_id' not in a['args']['event_latency']: return
            if kind=='MOUSE_DRAGGED':
                # Chromium records the event's generation timestamp even
                # when main-thread delivery is aligned with a later vsync.
                assert a['ts']<=tm<b['ts']
                t['generated_to_handler_ms']=(tm-a['ts'])/1000
                t['generated_to_frame_ms']=(b['ts']-a['ts'])/1000
            return (b['ts']-tm)/1000
        t['drag_frame_ms']=get('MOUSE_DRAGGED')
        t['release_frame_ms']=get('MOUSE_RELEASED')
        # For deferred redraws following a preview, report the first
        # matching compositor presentation after the full scene is ready.
        submissions=[(a['ts'],b['ts']) for a,b in renders if a['pid']==s['pid'] and
            tm<=a['ts'] and f['ts']<=b['ts']<f['ts']+100000 and b['ts']>a['ts']]
        t['next_frame_ms']=(min(b for a,b in submissions)-tm)/1000 if submissions else None
        after=[b for a,b in submissions if a>=f['ts']]
        t['full_submit_ms']=(min(after)-tm)/1000 if after else None
        if after and 'generated_to_handler_ms' in t:
            t['generated_to_redraw_ms']=t['generated_to_handler_ms']+t['full_submit_ms']
    stem=p.stem.removeprefix(prefix+'-ann-')
    p.with_name(target+'-ann-'+stem+'.json').write_text(json.dumps(out,indent=2)+'\n')
    for key in ['drag_ms','drag_frame_ms','release_frame_ms','next_frame_ms','full_submit_ms','generated_to_frame_ms']:
        data=[row[key] for row in out['trials'] if row.get(key) is not None]
        print(stem,key,len(data),round(median(data),2) if data else None)

if __name__=='__main__':
    for p in list(map(Path,sys.argv[1:])) or sorted(Path('.work').glob('trace-*ann-scale*.json')):
        result(p)
