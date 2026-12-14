"""Isolated 40-pixel drags, at rest between measurements, in an AnnZarro tab."""
from ann_window import base, directory, local_server, sync_playwright, OBSERVER, version
import os, sys, json, urllib.parse, statistics
from pathlib import Path

onscreen=os.getenv('HEADED')=='1'
trace=os.getenv('TRACE')=='1'
color=os.getenv('COLOR')=='1'
ARM = """() => {
    let plot=document.querySelector('.js-plotly-plot');
    const axis=()=>plot._fullLayout.xaxis.range[0];
    const before=axis();
    const span=plot._fullLayout.xaxis.range[1]-before;
    if (plot._fullLayout.dragmode!=='pan') throw new Error(plot._fullLayout.dragmode);
    const state=window.dragTest={before,span};
    function moving(e) {
        if (!(e.buttons & 1)) return;
        state.moved=performance.now();performance.mark('dragStarted');
        document.removeEventListener('mousemove',moving,true);
    }
    document.addEventListener('mousemove',moving,true);
    document.addEventListener('mouseup',()=>{
        state.released=performance.now();
        function tick(){
            let lod=plot.dataset.azLod || 'unthinned';
            if (lod==='preview'||lod==='stale') state.thinned=true;
            if (lod==='preview'||lod==='stale'||Math.abs(axis()-before)<span*.005) {
                requestAnimationFrame(tick);
                return;
            }
            state.changed=performance.now();performance.mark('fullDragState');
            state.after=axis();
            const groups=plot.data.filter(t=>t.x.length>1 && t.name?.startsWith('cell_type_'));
            state.n=groups.length ? groups.reduce((n,t)=>n+t.x.length,0):plot.data[0].x.length;
            state.groups=groups.length;
            state.lod=lod;
            requestAnimationFrame(()=>{
                state.ready=performance.now();
                state.drag_ms=state.ready-state.moved;
                state.release_ms=state.ready-state.released;
            });
        }
        tick();
    },{capture:true,once:true});
}"""

def measure(browser, root, name):
    page=browser.new_page(viewport=dict(width=1360,height=830),device_scale_factor=2)
    page.add_init_script('('+OBSERVER+')()')
    try:
        path=urllib.parse.quote(str(directory/name),safe='/')
        page.goto(root+'/?dataset_path='+path,wait_until='domcontentloaded')
        page.get_by_text(name,exact=True).first.wait_for(state='visible')
        page.get_by_text('Cell Plot',exact=True).first.click()
        page.wait_for_function('() => window.clockTest.ready > 0')
        if color:
            page.locator('select[id^=color-type-select-]').first.select_option('obs',timeout=9000)
            field=page.locator('select.axis-key-select:visible:has(option[value="cell_type"])').first
            field.wait_for(state='visible')
            if field.input_value()!='cell_type':
                field.select_option('cell_type')
            page.wait_for_function("""n => {
                const plot=document.querySelector('.js-plotly-plot');
                const groups=plot?.data?.filter(t=>t.x.length>1 && t.name?.startsWith('cell_type_'));
                return groups?.length===16 && groups.reduce((a,t)=>a+t.x.length,0)===n &&
                    !['preview','stale'].includes(plot.dataset.azLod);
            }""",arg=int(name[5:-5]))
        area=page.locator('.js-plotly-plot .nsewdrag').first
        area.hover()
        if page.evaluate("document.querySelector('.js-plotly-plot')._fullLayout.dragmode")!='pan':
            page.locator('.js-plotly-plot .modebar-btn[data-val=pan]').first.click()
        box=area.bounding_box()
        x,y=box['x']+box['width']*.5,box['y']+box['height']*.45
        if trace:
            browser.start_tracing(page=page,path=base/(('trace-color-' if color else 'trace-')+name+'.json'),categories=['benchmark','latencyInfo','input','blink.user_timing','viz'])
        trials=[]
        for j in range(int(os.getenv('DRAGS','11'))):
            # A fresh drag starts after the previous one has settled.
            page.wait_for_timeout(285+((j*37)%71))
            page.mouse.move(x,y)
            page.mouse.down()
            page.evaluate(ARM)
            page.mouse.move(x+(40 if j%2==0 else -40),y)
            page.mouse.up()
            try:
                page.wait_for_function('() => window.dragTest.ready > 0',timeout=8000)
            except Exception:
                print(page.evaluate('window.dragTest'))
                raise
            info=page.evaluate('window.dragTest')
            assert info['n']==int(name[5:-5]) and info['groups']==(16 if color else 0)
            assert info['drag_ms']>0 and info['release_ms']>0
            assert (info['after']-info['before'])*(1 if j%2==0 else -1)<0
            trials.append(info)
            print(name,j,info,flush=True)
        if trace:
            page.wait_for_timeout(160)
            browser.stop_tracing()
        out=dict(file=name,reader='annzarro '+version('annzarro'),chromium=browser.version,
                 plot_width=box['width'],plot_height=box['height'],trials=trials)
        prefix='trace' if trace else 'screen' if onscreen else 'pan'
        if color: prefix+='-color'
        (base/(prefix+'-ann-'+Path(name).stem+'.json')).write_text(json.dumps(out,indent=2)+'\n')
        print('median ms',name,statistics.median(t['drag_ms'] for t in trials),flush=True)
    finally:
        page.close()

if __name__=='__main__':
    os.environ['PLAYWRIGHT_BROWSERS_PATH']=str(base/'browsers')
    with local_server() as root, sync_playwright() as p:
        browser=p.chromium.launch(headless=not onscreen,args=['--use-angle=metal','--enable-gpu'])
        try:
            for name in sys.argv[1:] or ['scale100000.h5ad','scale1000000.h5ad','scale10000000.h5ad']:
                measure(browser,root,name)
        finally: browser.close()
