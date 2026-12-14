"""Local-only startup test of a stock AnnZarro browser session.
The server can read only the working copy of the fixtures."""
from pathlib import Path
from time import perf_counter,sleep
import os,sys,socket,subprocess,json,urllib.parse,urllib.request,contextlib
from playwright.sync_api import sync_playwright
from importlib.metadata import version

base=Path('.work').resolve()
directory=base/'fixtures'

@contextlib.contextmanager
def local_server():
    with socket.socket() as s:
        s.bind(('127.0.0.1',0))
        port=s.getsockname()[1]
    config=base/'local.yaml'
    config.write_text('server:\n  update_check: false\n  arbitrary_paths: none\nui:\n  defaults:\n    subset_threshold: 120000000\n')
    out=(base/'ann-local.log').open('w')
    cmd=[str(Path(sys.executable).with_name('annzarro')),'start','--config',str(config),
         '--host','127.0.0.1','--port',str(port),'--data-dir',str(directory),
         '--state-dir',str(base/'ann-state'),'--no-browser']
    proc=subprocess.Popen(cmd,stdout=out,stderr=subprocess.STDOUT)
    root=f'http://127.0.0.1:{port}'
    try:
        for _ in range(160):
            if proc.poll() is not None: raise RuntimeError('server exited, see .work/ann-local.log')
            try:
                with urllib.request.urlopen(root,timeout=.4) as r:
                    if r.status==200: break
            except OSError: sleep(.1)
        else: raise RuntimeError('server failed to start')
        yield root
    finally:
        if proc.poll() is None:
            proc.terminate()
            try: proc.wait(timeout=10)
            except subprocess.TimeoutExpired: proc.kill();proc.wait()
        out.close()


# Timestamp navigation to the automatically clicked Cell Plot and the next
# animation frame after the entire ScatterGL trace and its canvas exist.
OBSERVER="""() => {
    window.clockTest = {};
    document.addEventListener('click', e => {
        if (!window.clockTest.clicked && e.target.innerText?.trim()==='Cell Plot') {
            window.clockTest.clicked=performance.now();
        }
    },true);
    function tick(){
        const plot=document.querySelector('.js-plotly-plot');
        const trace=plot?.data?.[0];
        if (trace?.x?.length >= 100000 && trace.y?.length===trace.x.length &&
            plot._fullLayout && plot.querySelector('canvas.gl-canvas')?.width) {
            const state=window.clockTest;
            if (!state.traceAt) state.traceAt=performance.now();
            const lod=plot.dataset.azLod || 'unthinned';
            if (lod==='preview' || lod==='stale') {
                state.preview=true;requestAnimationFrame(tick);return;
            }
            state.lod=lod;
            state.n=trace.x.length;
            state.type=trace.type;
            state.canvases=plot.querySelectorAll('canvas.gl-canvas').length;
            state.canvasAt=performance.now();
            requestAnimationFrame(()=>{state.ready=performance.now()});
        } else { requestAnimationFrame(tick); }
    }
    requestAnimationFrame(tick);
}"""

def cell_count(name):
    if name=='atlas.h5ad': return 486134
    return int(name[5:-5])

def measure(browser,root,name,j):
    page=browser.new_page(viewport=dict(width=1360,height=830),device_scale_factor=2)
    page.add_init_script('('+OBSERVER+')()')
    path=urllib.parse.quote(str(directory/name),safe='/')
    page.goto(root+'/?dataset_path='+path,wait_until='domcontentloaded')
    page.get_by_text(name,exact=True).first.wait_for(state='visible',timeout=30000)
    page.get_by_text('Cell Plot',exact=True).first.click(timeout=20000)
    try:
        page.locator('.js-plotly-plot canvas.gl-canvas').first.wait_for(state='attached',timeout=30000)
        for _ in range(800):
            info=page.evaluate('window.clockTest')
            if 'ready' in info: break
            page.wait_for_timeout(50)
        assert info['clicked'] < info['canvasAt'] < info['ready'] and info['n']==cell_count(name),info
        info['click_ms']=info['ready']-info['clicked']
        info['gpu']=page.evaluate("""() => {const gl=document.createElement('canvas').getContext('webgl2'); if(!gl) return 'unavailable';
            const ext=gl.getExtension('WEBGL_debug_renderer_info');return ext && gl.getParameter(ext.UNMASKED_RENDERER_WEBGL)}""")
        assert 'Metal' in info['gpu']
        print(name,j,info,flush=True)
        if j==0: page.screenshot(path=str(base/f'reference-{name}.png'))
        return info
    except Exception:
        print(page.evaluate('window.clockTest'),page.locator('body').inner_text()[:650])
        page.screenshot(path=str(base/'ann-window-error.png'))
        raise
    finally:
        page.close()

if __name__=='__main__':
    os.environ['PLAYWRIGHT_BROWSERS_PATH']=str(base/'browsers')
    with local_server() as root, sync_playwright() as p:
        browser=p.chromium.launch(headless=True,args=['--use-angle=metal','--enable-gpu'])
        try:
            for name in sys.argv[1:] or ['scale100000.h5ad','scale1000000.h5ad','scale10000000.h5ad']:
                trials=[measure(browser,root,name,j) for j in range(int(os.getenv('REPEATS','5')))]
                out=dict(file=name,reader='annzarro '+version('annzarro'),chromium=browser.version,trials=trials)
                (base/('window-ann-'+Path(name).stem+'.json')).write_text(json.dumps(out,indent=2)+'\n')
        finally: browser.close()
