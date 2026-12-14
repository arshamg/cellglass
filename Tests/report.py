"""Validate and publish local trials, including every case in the fixed suite."""
from __future__ import annotations
from pathlib import Path
from statistics import median
from importlib.metadata import version
from datetime import date, datetime
import json,math,platform,re,subprocess

work=Path('.work')
out=Path('Docs')
out.mkdir(exist_ok=True)
files={
    'heart':'Adult heart, full H5AD',
    'preview':'Adult heart, preview H5AD',
    'excerpt-v2':'Heart preview, Zarr 2',
    'excerpt-v3':'Heart preview, Zarr 3',
    'scale100000':'100k synthetic H5AD',
    'scale1000000':'1M synthetic H5AD',
    'scale10000000':'10M synthetic H5AD',
    'million-v2':'1M synthetic Zarr 2',
    'million-v3':'1M synthetic Zarr 3',
    'linked':'Linked H5AD',
    'linked-v2':'Linked Zarr 2',
    'linked-v3':'Linked Zarr 3',
}
sizes=['scale100000','scale1000000','scale10000000']
def read(name):
    p=work/(name+'.json')
    if not p.exists() and name=='ann-heart': p=work/'ann-Heart.json'
    return json.loads(p.read_text())
def pair(name,prefix='',ann=None):
    a=read(f'{prefix}glass-{name}')
    b=read(f'{ann if ann is not None else prefix}ann-{name}')
    assert a['file']==b['file'] and b['reader']=='annzarro '+version('annzarro')
    return a,b
def measure(data,name):
    rows=[r[name] for r in data['trials'] if r.get(name) is not None]
    assert rows and min(rows)>0
    return median(rows)
def fmt(n):
    return f'{n:,.4f}' if n<.01 else f'{n:,.3f}' if n<1 else f'{n:,.2f}'
def unit(a,b):
    return f'{fmt(a)} / {fmt(b)}'
def stats(a,b):
    return f'{unit(a,b)} | {b/a:.2f}×'
def raw(a,b):
    return {'cellglass':a,'annzarro':b}

tables={'readers':{},'rows':{},'windows':{},'pans':{},'interleaved':{}}
paired_rows=[]
paired_wins=0
pair_count=0
columns=[];slices=[];windows=[];pan=[];colored=[];queued=[];frames=[];memory=[]
wins=dict(map_ms=0,column_ms=0,repeat_ms=0)
rowwins=0
for key,label in files.items():
    a,b=pair(key)
    assert a['checksums']==b['checksums'] and len(a['checksums'])==3
    assert a['points']==b['points']
    assert len(a['trials'])==len(b['trials'])==(3 if key=='heart' else 7)
    assert len(a['frame_samples_ms'])==len(a['gpu_samples_ms'])==40
    assert len(a['box_samples_ms'])==10
    stats_line=[]
    for k in wins:
        x,y=(measure(row,k) for row in [a,b])
        assert math.isclose(a['median'][k],x) and math.isclose(b['median'][k],y)
        wins[k]+=x<y
        stats_line.append(stats(x,y))
    columns.append(f"| {label} | {a['points']:,} | "+' | '.join(stats_line)+' |')
    frames.append(f"| {label} | {fmt(a['median']['map_draw_ms'])} | {fmt(a['frame_ms'])} | {fmt(a['p95_frame_ms'])} | {fmt(a['gpu_ms'])} | {fmt(a['box_ms'])} |")
    memory.append(f"| {label} | {a['peak_process_bytes']/2**20:.1f} | {b['peak_process_bytes']/2**20:.1f} |")
    tables['readers'][key]=raw(a,b)
    interleaved=read('paired-'+key)
    assert interleaved['file']==a['file'] and interleaved['version']==version('annzarro')
    measurements=interleaved['trials']
    assert len(measurements)==(4 if key=='heart' else 8)
    for i,d in enumerate(measurements):
        assert d['first']==('cellglass' if i%2==0 else 'annzarro')
    for sample in [interleaved['warmup']]+measurements:
        for program in ['cellglass','annzarro']:
            assert sample[program]['checksums']==a['checksums']
            assert sample[program]['points']==a['points']
    lines=[]
    for metric in wins:
        left,right=[median(d[name][metric] for d in measurements) for name in ['cellglass','annzarro']]
        assert [left,right]==interleaved['medians'][metric]
        assert min(left,right)>0
        paired_wins+=left<right
        lines.append(stats(left,right))
    pair_count+=len(measurements)
    paired_rows.append(f"| {label} | "+' | '.join(lines)+' |')
    tables['interleaved'][key]=interleaved
    if key.startswith('linked'):
        x,y=pair(key,'rows-')
        tables['rows'][key]=raw(x,y)
        for field in ['X','layers/other','obsp','varp']:
            u,v=x['slices'][field],y['slices'][field]
            assert len(u['checksums'])==11 and u['checksums']==v['checksums']
            m,n=median(u['times_ms']),median(v['times_ms'])
            slices.append(f"| {label} | {field} | {stats(m,n)} |")
            rowwins+=m<n

for k in ['atlas']+sizes:
    label=files['heart' if k=='atlas' else k]
    a,b=pair(k,'window-')
    n=tables['readers']['heart' if k=='atlas' else k]['cellglass']['points']
    for row in a,b:
        assert len(row['trials'])==5 and all(r['n']==n for r in row['trials'])
    assert all(t['type']=='scattergl' and 'Metal' in t['gpu'] and t['lod'] not in ('stale','preview') for t in b['trials'])
    windows.append(f"| {label} | {fmt(measure(a,'main_ms'))} | {fmt(measure(b,'ready'))} | {fmt(measure(a,'open_ms'))} | {fmt(measure(b,'click_ms'))} |")
    tables['windows'][k]=raw(a,b)

for k in sizes:
    a,b=pair(k,'pan-','screen-')
    n=tables['readers'][k]['cellglass']['points']
    for row in a,b:
        assert len(row['trials'])==21 and all(r['n']==n for r in row['trials'])
    assert all(t['lod'] not in ('stale','preview') for t in b['trials'])
    values=[measure(a,'gpu_done_ms'),measure(a,'drag_ms'),measure(b,'drag_frame_ms'),
            measure(b,'release_frame_ms'),measure(b,'drag_ms'),measure(b,'next_frame_ms')]
    pan.append(f"| {n:,} | "+' | '.join(map(fmt,values))+' |')
    c=read('screen-color-ann-'+k)
    assert c['file']==b['file'] and len(c['trials'])==21
    assert all(t['groups']==16 and t['n']==n and t['lod'] not in ('stale','preview') for t in c['trials'])
    same=[measure(a,'drag_ms'),measure(c,'drag_frame_ms'),measure(c,'release_frame_ms'),
          measure(c,'full_submit_ms'),measure(b,'full_submit_ms')]
    colored.append(f"| {n:,} | "+' | '.join(map(fmt,same))+' |')
    q=read('queued-glass-'+k)
    assert q['file']==b['file'] and len(q['trials'])==21
    assert all(t['n']==n and 0<t['queue_ms']<=t['submit_ms']<t['gpu_done_ms']<t['drag_ms'] for t in q['trials'])
    for ref in b,c:
        assert all(t.get('generated_to_frame_ms') and t.get('generated_to_redraw_ms') and
                   t.get('drag_frame_ms') and t.get('release_frame_ms') for t in ref['trials'])
    early=[measure(q,'queue_ms'),measure(q,'drag_ms'),measure(c,'generated_to_handler_ms'),
           measure(c,'generated_to_frame_ms'),measure(c,'generated_to_redraw_ms'),measure(b,'generated_to_frame_ms')]
    queued.append(f"| {n:,} | "+' | '.join(map(fmt,early))+' |')
    tables['pans'][k]=dict(**raw(a,b),annzarro_cell_type=c,cellglass_queued=q)

index=read('index-heart')
assert len(index['times_ms'])==10 and index['checksums'][0]==tables['readers']['heart']['annzarro']['checksums'][2]
search=read('search')
assert len(search['times_ms'])==300
geom=[]
for m in re.finditer(r'mask CRC32 (\d+) original ([\d.]+) ms\npoints (\d+) sides (\d+) hits (\d+) lasso ([\d.]+) ms pick ([\d.]+) ms',(work/'geometry.log').read_text()):
    geom.append(dict(zip(['crc32','baseline_ms','points','sides','hits','lasso_ms','pick_ms'],map(float,m.groups()))))
assert len(geom)==7
first=tables['readers']['heart']['cellglass']
host=dict(chip=first['gpu'],cpu_count=first['cpus'],ram_gib=first['memory_bytes']/2**30,
          os='macOS '+platform.mac_ver()[0],arch=platform.machine(),python=platform.python_version(),
          swift=subprocess.check_output(['xcrun','swiftc','--version'],text=True).splitlines()[0],
          packages={k:version(k) for k in ['annzarro','anndata','numpy','scipy','h5py','zarr','playwright']})
grid_lines=[]
tables['gridtiming']={}
for name,label,points in [
    ('scale1000000','1M synthetic H5AD',1000000),
    ('1c88f927-bcbb-4bb1-9881-281842945a2d','Tabula Sapiens',1136218),
    ('5f863718-02a6-46cb-83e7-52be988b915b','Human Lung Cell Atlas',2282447),
    ('scale10000000','10M synthetic H5AD',10000000)
]:
    if not name.startswith('scale') and not (work/('gridtiming-'+name+'.json')).exists(): continue
    sample=read('gridtiming-'+name)
    t=sample['trials']
    assert sample['n']==points and len(t)==sample['checked']==120
    assert [x['frame'] for x in t]==list(range(1,121)) and sum(x['hit'] for x in t)==sample['hits']
    assert sample['width']==1744 and sample['height']==1384
    tables['gridtiming'][name]=sample
    cached,rebuilt=measure(sample,'ms'),measure(sample,'rebuild_ms')
    worst=sorted(x['ms'] for x in t)[113]
    grid_lines.append(f"| {label} | {points:,} | {sample['hits']} | {fmt(cached)} | {fmt(worst)} | {fmt(rebuilt)} | {rebuilt/cached:.2f}× |")
timestamps=[datetime.fromtimestamp(p.stat().st_mtime).date() for p in
            [work/(prefix+file+'.json') for prefix in ('window-glass-','window-ann-','pan-glass-','screen-color-ann-','queued-glass-') for file in sizes]]
screen_dates=str(min(timestamps)) if min(timestamps)==max(timestamps) else f"{min(timestamps)} through {max(timestamps)}"
data=dict(date=str(date.today()),screen_dates=screen_dates,host=host,**tables,index=index,search=search,geometry=geom)
raw_text=json.dumps(data,ensure_ascii=False,indent=2,allow_nan=False)
assert '/Users/' not in raw_text
(out/'measurements.json').write_text(raw_text+'\n')
def fmed(field):
    return fmt(median(g[field] for g in geom))
m10=tables['readers']['scale10000000']['cellglass']
text=f"""# Cellglass and AnnZarro

Report generated on {data['date']}. Window and drag trials date from {screen_dates}. All tests ran on an {host['chip']} with {host['cpu_count']} CPU cores, {host['ram_gib']:g} GiB of unified memory and {host['os']}. The reference was the published [AnnZarro {version('annzarro')}](https://pypi.org/project/annzarro/{version('annzarro')}/) Python package with its own browser UI. [All trials and checksums](measurements.json) and [the benchmark scripts](../Tests/benchmark.sh) are included.

**When alternating the order of the two readers, Cellglass had the lower median in {paired_wins} of {len(files)*len(wins)} cases.** Each trial includes an independent check of coordinates, category codes and the first gene. The [additional run under changing system load](Loaded.md) captured slower results and reversals in several file reads. This is why the interleaved measurements are included.

In the separate sequential suite on this Mac, Cellglass had the lower median in {wins['map_ms']} of 12 map loads, {wins['column_ms']} of 12 first gene lookups, {wins['repeat_ms']} of 12 repeated lookups and {rowwins} of 12 focused-row cases. These are separate reader operations. Scroll down for window opening and panning, which include UI work and have different timing boundaries.

Times are medians in milliseconds unless stated otherwise. Each paired result gives **Cellglass / AnnZarro**. Multipliers divide the AnnZarro time by the Cellglass time. Both programs read the same files locally, sequentially, with warm filesystem caches. Neither app uses a prebuilt gene index in these comparisons. Results can vary with machine, storage, power state, competing work, display, file encoding, and data distribution.

## Opening a window

The window and drag tables use one set of samples. The [additional run](Loaded.md) shares these samples in the original release and records separate runs of the readers, offscreen rendering, search, selection and indexing. Measurements of continuous panning below are offscreen.

| Dataset | Cellglass from main | AnnZarro from navigation | Cellglass from open | AnnZarro from Cell Plot click |
|---|---:|---:|---:|---:|
{chr(10).join(windows)}

Five trials per dataset. Each Cellglass run starts a new optimized Swift process with a 1360 × 830 window. It uses the production loading and drawing code with a timing hook, suppresses application activation and recent-file updates, and finishes on the first nonempty Metal drawable's presentation timestamp. The main clock excludes dynamic loader work before main. The open clock begins after creating the window. The recorded process lifetime includes termination, so it is only a loose upper bound on time to first plot.

AnnZarro starts once on loopback. An already running headless Chromium {tables['windows']['atlas']['annzarro']['chromium']} with ANGLE Metal opens each dataset in a fresh page, then Playwright clicks Cell Plot. The stop condition is a ScatterGL canvas with the expected full point count, no preview or stale flag, then another animation frame. The viewport uses the same dimensions at 2×. The full-data threshold is set to 120 million cells. The two UIs have different panel sizes and default colors. Cellglass starts colored by annotation and AnnZarro starts with constant color. These clocks describe the two workflows. A browser callback cannot prove physical screen presentation. There was no Electron startup, remote data access or server initialization inside the reference timer.

## Panning in a real window

| Cells | Cellglass GPU finished | Cellglass presented | Chrome drag frame | Chrome release frame | AnnZarro full state + RAF | Chrome next presentation |
|---:|---:|---:|---:|---:|---:|---:|
{chr(10).join(pan)}

Each run issues 21 isolated 40-point horizontal drags, alternating direction, with a deterministic 285–355 ms gap to vary display phase. The foreground native window receives AppKit mouse events. The other window is a separate visible Chrome for Testing instance displaying AnnZarro on loopback. Each clock starts as the drag movement reaches the app. The plots show the same number of cells. The native canvas is {tables['pans'][sizes[0]]['cellglass']['plot_width']} × {tables['pans'][sizes[0]]['cellglass']['plot_height']} points and the reference data region is {tables['pans'][sizes[0]]['annzarro']['plot_width']:g} × {tables['pans'][sizes[0]]['annzarro']['plot_height']:g} CSS pixels in their respective default workspaces.

- Cellglass records command buffer GPU completion and the changed camera's drawable presentation. It submits a single full-data image for each isolated drag.
- Chrome's first two columns use the compositor trace for the drag and release input events. A drag frame can include a provisional view. The browser's animation-frame timer waits for a changed range after mouseup and no preview or stale flag. The final column is the earliest traced renderer presentation after that full state was observed, from a frame submitted since the input. Presentation feedback is a proxy for what the user sees and cannot identify the exact pixels in that frame.
- A browser may respond to a drag before it finishes drawing. Compare the first response and settled view separately. Neither GPU completion time nor a browser requestAnimationFrame callback measures display latency on its own. This test says nothing about sustained frame rate.

### Same annotation in both apps

| Cells | Cellglass presented | Chrome drag frame | Chrome release frame | Chrome full redraw with cell types | Chrome full redraw with default color |
|---|---:|---:|---:|---:|---:|
{chr(10).join(colored)}

The first table uses both apps’ default colors. This second run sets AnnZarro to the same 16-group cell_type annotation used by Cellglass. The test checks that the 16 real series contain all points. It excludes single-marker legend and focus overlays. Cellglass uses one Metal pass for small plots. At high density it computes a grid and shades the visible region. Short whole-pixel pans can reuse the same grid. The native timings here are the same samples as above.

For the full-redraw columns we require both the submission and presentation of a renderer frame to follow the browser’s full-state observation. This excludes frames that were already in flight when the mouse was released. No renderer reports which cells reached the physical screen. Chrome’s earlier drag response can lead the native presentation, while Cellglass completes its full update sooner on these inputs. These figures cannot establish universal dominance.

### Including event delivery

| Cells | AppKit dispatch | Cellglass presented | Chrome to page handler | Chrome drag frame | Chrome full redraw | Chrome drag with default color |
|---|---:|---:|---:|---:|---:|---:|
{chr(10).join(queued)}

This table includes the time each event spent waiting for delivery. Both plots use the same cell types except in the final column. An additional 21 drags at each size go through [AppKit’s event queue](https://developer.apple.com/documentation/appkit/nsapplication/postevent(_:atstart:)). The clock starts just before posting the movement. The first column stops at a local event monitor and the second ends at Metal presentation. The press, drag and release are queued together. No events go to other applications.

For the same Chrome trials shown above, the earlier start is the generated timestamp in [Chromium’s EventLatency trace](https://github.com/chromium/chromium/blob/main/cc/metrics/event_latency_tracing_recorder.cc). The next three columns end when the page receives the movement, at the first drag presentation, and at a presentation submitted after the full state was observed. The last column uses the first drag presentation with AnnZarro’s constant color. Each column is a separate median. These are synthetic application events with different injection paths, independent display phases and different coalescing policies. They exclude hardware input latency and physical scanout.

## Interleaved reader measurements

| Input | Map (ms) | Ratio | First gene (ms) | Ratio | Same gene (ms) | Ratio |
|---|---:|---:|---:|---:|---:|---:|
{chr(10).join(paired_rows)}

The [paired test](../Tests/paired.py) keeps one [native process](../Tests/Paired.swift) and one AnnZarro process alive. Each opens a fresh reader per trial. Each dataset has a warm-up pair followed by eight measured pairs, or four for the full heart file. The medians cover {pair_count} pairs across the suite and exclude the 12 warm-ups. Cellglass goes first in half the pairs. Import costs, per-pair communication and feature-name loading are outside these clocks. Timers cover the same operations as below. The report checks both readers against the stored checksums for every pair including warm-up. Ratios compare the two medians. Results do not imply that every trial was faster.

## Sequential reader measurements

| Input | Cells | Map (ms) | Ratio | First gene (ms) | Ratio | Same gene (ms) | Ratio |
|---|---:|---:|---:|---:|---:|---:|---:|
{chr(10).join(columns)}

The full dataset is the [adult heart atlas](https://doi.org/10.1038/s41586-020-2797-4) from [CZ CELLxGENE](https://cellxgene.cziscience.com/collections/b52eb423-5d0d-4645-b217-e1c6d38b2e72). It is a 2,953,098,273-byte gzip-compressed CSR H5AD with 32,383 features. The bundled viewer excerpt retains every position and 24 genes in CSC. Synthetic H5AD inputs have two stored coordinates, two categorical fields, and a 256-column CSC matrix with eight values per row. The linked fixture also has synthetic square matrices, a CSR layer and gene coordinates. Zarr variants use AnnData's default codecs. See [fixtures.py](../Tests/fixtures.py) and [zarr_cases.py](../Tests/zarr_cases.py).

Each trial creates a fresh reader. The full heart file uses three trials and every other input uses seven. The map clock includes opening metadata, fetching X_umap and cell_type codes and labels. Cellglass also computes bounds and label positions. AnnZarro's reader returns its own metadata, which can include more information. No rendering or HTTP is included. Feature-name reading in Cellglass is separately recorded. Both gene clocks read column zero, then repeat the same request using the same reader. The native repeat can return an immutable cached buffer. The apps do different amounts of copying. The reference calls [the installed readers](../Tests/ann_reference.py) in process. Imports, Metal initialization, name searches, visible updates and indexing are outside these clocks.

Coordinates, category codes and the first expression vector matched on all 12 inputs after conversion to little-endian Float32 and CRC32 comparison. The regression checks cover these arrays only. Other datasets and rendered images can differ.

## Linked cells and genes

| Fixture | Matrix | Focused row (ms) | Ratio |
|---|---|---:|---:|
{chr(10).join(slices)}

Each program fetches 11 distinct rows from each stored matrix and densifies the row. All 132 row checksums matched. The same fixed row indices and call order appear in [ann_links.py](../Tests/ann_links.py) and [Harness.swift](../Tests/Harness.swift).

## Native graphics and selection

| Input | Map through draw | Frame | Frame p95 | GPU | Rectangle |
|---|---:|---:|---:|---:|---:|
{chr(10).join(frames)}

The offscreen Metal test uses 1920 × 1440 pixels at 2× with the default style. After a warm-up, each of 40 pan and zoom samples includes encoding, submission and waiting for completion. GPU time comes from command buffer timestamps. The rectangle clock includes creating a mask and testing all cells, over ten trials. At 750,000 cells or more with small 2D points, a compute pass visits all points and chooses a representative per occupied pixel, giving highlighted cells priority. This differs visually from individual alpha blending. The optional sprite setting and depth-tested 3D path have different costs. Each measured sample changes zoom, which invalidates the reusable grid. These measurements exclude the compositor, display refresh, text and side panels.

For short pans at fixed scale, the grid extends up to 192 pixels outside each edge. Camera translation is rounded to 1/256 pixel. A crop can be reused if the subpixel offset and point priorities are unchanged and the whole viewport fits. [GridCheck.swift](../Tests/GridCheck.swift) compares cached and freshly rendered images byte for byte across 25 cases covering translations, zoom, focus, selection, color, invalid coordinates and overlaps.

### Continuous panning offscreen

| Input | Cells | Reuses out of 120 | Frame | Frame p95 | Force grid rebuild | Ratio |
|---|---:|---:|---:|---:|---:|---:|
{chr(10).join(grid_lines)}

[GridTiming.swift](../Tests/GridTiming.swift) translates each view by four physical pixels per step at fixed zoom, using a 1744 × 1384 target. All {len(grid_lines)*120} normal frames matched forced rebuilds byte for byte, including steps that crossed the grid boundary. For the control, an extra draw with a different subpixel alignment invalidates the grid before the timed render. Both paths use the same code on the same GPU. The two measured draws alternate order and each includes waiting for GPU completion. The extra draw, readback and comparisons are outside the clock. This ratio compares two paths in Cellglass. It does not measure the window server, sustained display rate or AnnZarro. Run the network checks before the benchmark to include the two public Zarr maps.

### Point selection

Seven additional 10-million-point arrays test a 256-edge lasso. A parallel all-edge baseline took {fmed('baseline_ms')} ms and the banded NEON implementation took **{fmed('lasso_ms')} ms**. The masks were compared byte for byte each time. Nearest-point lookup took {fmed('pick_ms')} ms. This baseline is the original Cellglass method. [GeometryCheck.c](../Tests/GeometryCheck.c) also verifies crossed polygons, degenerate edges, exact vertices, missing positions, masks and focus against scalar code.

### Optional local indexing and search

The full heart index built in {index['build_s']:.2f} s and occupied {index['size']}. It contains a derivative copy of the matrix values in the Mac's Caches folder. Ten distinct indexed reads after reopening, checked against the original matrix, took a median of {fmt(median(index['times_ms']))} ms. Search over {search['features']:,} feature names and IDs took {fmt(median(search['times_ms']))} ms per query, p95 {fmt(sorted(search['times_ms'])[284])} ms across 300 queries. [See the exact queries](../Tests/Harness.swift). These tests have no AnnZarro counterpart.

## Process memory

| Input | Cellglass (MiB) | AnnZarro (MiB) |
|---|---:|---:|
{chr(10).join(memory)}

Each figure is the high-water RSS returned by getrusage on macOS in a separate process for one dataset. The Cellglass process includes offscreen rendering and the AnnZarro reader process includes Python imports. The browser UI, other processes, driver allocations and system file cache are outside this measure. Allocations shared with the GPU may be accounted differently by macOS. These are process measurements, with no claim about whole-system memory, battery life or every dataset.

## Reproduce

From the [project directory](../README.md) on an Apple Silicon Mac with a logged-in graphical session, follow the build prerequisites and run

~~~sh
Tests/prepare.sh env scale heart chromium
Tests/run.sh unit ui
Tests/benchmark.sh
~~~

Run **Tests/run.sh network** between the unit tests and the benchmark to include the public maps in the panning test. These optional checks validate map counts and checksums for [all 52 entries](catalog-checks.json), including overlapping subsets, and exercise full download, corruption rejection and resume on a smaller dataset. They do not download every full matrix. The synthetic files and browser test profile stay under the project's ignored .work directory. Reproduction needs several GB for fixtures, the browser and the 2.95 GB source file, plus space for a temporary index. The report generator checks the expected trials and array digests and preserves measured losses.
"""
(out/'Performance.md').write_text(text)
print('Reader wins',wins,'row wins',rowwins,'of 12 each')
for line in windows+pan: print(line)

