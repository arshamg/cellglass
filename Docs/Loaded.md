# Additional run during changing system load

This earlier sequential run produced 41 lower medians for Cellglass out of 48 reader cases. The one-minute load average rose above 20 on the 14-core Mac during the native part of the run. Background load varied during the test. The seven slower cases are preserved below. For an alternating-order comparison, see [the main report](Performance.md). Both reports use the same window and drag samples.

Collected on 2026-12-12 and 2026-12-13 on an Apple M4 Max with 14 CPU cores, 36 GiB of unified memory and macOS 15.7.4. The reference was the published [AnnZarro 0.9.3](https://pypi.org/project/annzarro/0.9.3/) Python package with its own browser UI. [All trials and checksums](loaded-trials.json) and [the benchmark scripts](../Tests/benchmark.sh) are included.

**On this Mac, Cellglass had the lower median in 9 of 12 map loads, 8 of 12 first gene lookups, 12 of 12 repeated lookups and 12 of 12 focused-row cases.** These are separate reader operations. Scroll down for window opening and panning, which include UI work and have different timing boundaries.

Times are medians in milliseconds unless stated otherwise. Each paired result gives **Cellglass / AnnZarro**. Multipliers divide the AnnZarro time by the Cellglass time. Both programs read the same files locally, sequentially, with warm filesystem caches. Neither app uses a prebuilt gene index in these comparisons. Results can vary with machine, storage, power state, competing work, display, file encoding, and data distribution.

## Opening a window

| Dataset | Cellglass from main | AnnZarro from navigation | Cellglass from open | AnnZarro from Cell Plot click |
|---|---:|---:|---:|---:|
| Adult heart, full H5AD | 490.35 | 4,783.40 | 227.16 | 1,224.50 |
| 100k synthetic H5AD | 670.00 | 3,134.70 | 245.18 | 664.50 |
| 1M synthetic H5AD | 460.26 | 6,460.90 | 207.26 | 2,551.90 |
| 10M synthetic H5AD | 466.58 | 4,819.80 | 218.10 | 1,508.20 |

Five trials per dataset. Each Cellglass run starts a new optimized Swift process with a 1360 × 830 window. It uses the production loading and drawing code with a timing hook, suppresses application activation and recent-file updates, and finishes on the first nonempty Metal drawable's presentation timestamp. The main clock excludes dynamic loader work before main. The open clock begins after creating the window. The recorded process lifetime includes termination, so it is only a loose upper bound on time to first plot.

AnnZarro starts once on loopback. An already running headless Chromium 160.0.8195.19 with ANGLE Metal opens each dataset in a fresh page, then Playwright clicks Cell Plot. The stop condition is a ScatterGL canvas with the expected full point count, no preview or stale flag, then another animation frame. The viewport uses the same dimensions at 2×. The full-data threshold is set to 120 million cells. The two UIs have different panel sizes and default colors. Cellglass starts colored by annotation and AnnZarro starts with constant color. These clocks describe the two workflows. A browser callback cannot prove physical screen presentation. There was no Electron startup, remote data access or server initialization inside the reference timer.

## Panning in a real window

| Cells | Cellglass GPU finished | Cellglass presented | Chrome drag frame | Chrome release frame | AnnZarro full state + RAF | Chrome next presentation |
|---:|---:|---:|---:|---:|---:|---:|
| 100,000 | 1.06 | 24.33 | 18.76 | 52.80 | 37.40 | 20.36 |
| 1,000,000 | 0.878 | 21.93 | 19.64 | 44.62 | 30.10 | 19.64 |
| 10,000,000 | 0.916 | 20.73 | 19.63 | 27.97 | 197.60 | 202.71 |

Each run issues 21 isolated 40-point horizontal drags, alternating direction, with a deterministic 285–355 ms gap to vary display phase. The foreground native window receives AppKit mouse events. The other window is a separate visible Chrome for Testing instance displaying AnnZarro on loopback. Each clock starts as the drag movement reaches the app. The plots show the same number of cells. The native canvas is 872 × 692 points and the reference data region is 1190 × 278 CSS pixels in their respective default workspaces.

- Cellglass records command buffer GPU completion and the changed camera's drawable presentation. It submits a single full-data image for each isolated drag.
- Chrome's first two columns use the compositor trace for the drag and release input events. A drag frame can include a provisional view. The browser's animation-frame timer waits for a changed range after mouseup and no preview or stale flag. The final column is the earliest traced renderer presentation after that full state was observed, from a frame submitted since the input. Presentation feedback is a proxy for what the user sees and cannot identify the exact pixels in that frame.
- A browser may respond to a drag before it finishes drawing. Compare the first response and settled view separately. Neither GPU completion time nor a browser requestAnimationFrame callback measures display latency on its own. This test says nothing about sustained frame rate.

### Same annotation in both apps

| Cells | Cellglass presented | Chrome drag frame | Chrome release frame | Chrome full redraw with cell types | Chrome full redraw with default color |
|---|---:|---:|---:|---:|---:|
| 100,000 | 24.33 | 19.64 | 36.28 | 36.27 | 52.80 |
| 1,000,000 | 21.93 | 19.64 | 52.96 | 52.96 | 44.62 |
| 10,000,000 | 20.73 | 19.59 | 28.00 | 243.47 | 211.27 |

The first table uses both apps’ default colors. This second run sets AnnZarro to the same 16-group cell_type annotation used by Cellglass. The test checks that the 16 real series contain all points. It excludes single-marker legend and focus overlays. Cellglass uses one Metal pass for small plots. At high density it computes a grid and shades the visible region. Short whole-pixel pans can reuse the same grid. The native timings here are the same samples as above.

For the full-redraw columns we require both the submission and presentation of a renderer frame to follow the browser’s full-state observation. This excludes frames that were already in flight when the mouse was released. No renderer reports which cells reached the physical screen. Chrome’s earlier drag response can lead the native presentation, while Cellglass completes its full update sooner on these inputs. These figures cannot establish universal dominance.

### Including event delivery

| Cells | AppKit dispatch | Cellglass presented | Chrome to page handler | Chrome drag frame | Chrome full redraw | Chrome drag with default color |
|---|---:|---:|---:|---:|---:|---:|
| 100,000 | 1.20 | 24.38 | 3.40 | 23.24 | 37.02 | 30.15 |
| 1,000,000 | 1.62 | 20.78 | 3.41 | 22.98 | 56.30 | 23.67 |
| 10,000,000 | 1.09 | 24.37 | 3.62 | 23.49 | 245.04 | 23.43 |

This table includes the time each event spent waiting for delivery. Both plots use the same cell types except in the final column. An additional 21 drags at each size go through [AppKit’s event queue](https://developer.apple.com/documentation/appkit/nsapplication/postevent(_:atstart:)). The clock starts just before posting the movement. The first column stops at a local event monitor and the second ends at Metal presentation. The press, drag and release are queued together. No events go to other applications.

For the same Chrome trials shown above, the earlier start is the generated timestamp in [Chromium’s EventLatency trace](https://github.com/chromium/chromium/blob/main/cc/metrics/event_latency_tracing_recorder.cc). The next three columns end when the page receives the movement, at the first drag presentation, and at a presentation submitted after the full state was observed. The last column uses the first drag presentation with AnnZarro’s constant color. Each column is a separate median. These are synthetic application events with different injection paths, independent display phases and different coalescing policies. They exclude hardware input latency and physical scanout.

## Direct reader measurements

| Input | Cells | Map (ms) | Ratio | First gene (ms) | Ratio | Same gene (ms) | Ratio |
|---|---:|---:|---:|---:|---:|---:|---:|
| Adult heart, full H5AD | 486,134 | 12.50 / 56.31 | 4.51× | 3,052.92 / 29,126.07 | 9.54× | 0.0065 / 0.347 | 53.40× |
| Adult heart, preview H5AD | 486,134 | 9.25 / 21.47 | 2.32× | 4.71 / 8.33 | 1.77× | 0.0048 / 0.089 | 18.73× |
| Heart preview, Zarr 2 | 486,134 | 41.27 / 64.88 | 1.57× | 9.92 / 14.08 | 1.42× | 0.0045 / 0.301 | 67.60× |
| Heart preview, Zarr 3 | 486,134 | 48.19 / 78.70 | 1.63× | 26.20 / 20.36 | 0.78× | 0.0068 / 0.262 | 38.63× |
| 100k synthetic H5AD | 100,000 | 2.07 / 1.99 | 0.96× | 0.592 / 0.561 | 0.95× | 0.0030 / 0.061 | 20.42× |
| 1M synthetic H5AD | 1,000,000 | 7.50 / 2.93 | 0.39× | 1.98 / 0.941 | 0.48× | 0.0045 / 0.065 | 14.30× |
| 10M synthetic H5AD | 10,000,000 | 45.43 / 12.10 | 0.27× | 18.29 / 4.42 | 0.24× | 0.0054 / 0.114 | 21.12× |
| 1M synthetic Zarr 2 | 1,000,000 | 32.19 / 84.46 | 2.62× | 8.15 / 16.28 | 2.00× | 0.0041 / 0.580 | 141.99× |
| 1M synthetic Zarr 3 | 1,000,000 | 38.09 / 66.32 | 1.74× | 12.71 / 18.89 | 1.49× | 0.0064 / 0.469 | 73.06× |
| Linked H5AD | 100,000 | 9.67 / 13.72 | 1.42× | 0.705 / 1.81 | 2.57× | 0.0031 / 0.145 | 46.39× |
| Linked Zarr 2 | 100,000 | 27.59 / 48.25 | 1.75× | 4.59 / 9.29 | 2.02× | 0.0040 / 0.219 | 55.44× |
| Linked Zarr 3 | 100,000 | 13.26 / 69.99 | 5.28× | 3.62 / 17.78 | 4.91× | 0.0043 / 0.243 | 56.18× |

The full dataset is the [adult heart atlas](https://doi.org/10.1038/s41586-020-2797-4) from [CZ CELLxGENE](https://cellxgene.cziscience.com/collections/b52eb423-5d0d-4645-b217-e1c6d38b2e72). It is a 2,953,098,273-byte gzip-compressed CSR H5AD with 32,383 features. The bundled viewer excerpt retains every position and 24 genes in CSC. Synthetic H5AD inputs have two stored coordinates, two categorical fields, and a 256-column CSC matrix with eight values per row. The linked fixture also has synthetic square matrices, a CSR layer and gene coordinates. Zarr variants use AnnData's default codecs. See [fixtures.py](../Tests/fixtures.py) and [zarr_cases.py](../Tests/zarr_cases.py).

Each trial creates a fresh reader. The full heart file uses three trials and every other input uses seven. The map clock includes opening metadata, fetching X_umap and cell_type codes and labels. Cellglass also computes bounds and label positions. AnnZarro's reader returns its own metadata, which can include more information. No rendering or HTTP is included. Feature-name reading in Cellglass is separately recorded. Both gene clocks read column zero, then repeat the same request using the same reader. The native repeat can return an immutable cached buffer. The apps do different amounts of copying. The reference calls [the installed readers](../Tests/ann_reference.py) in process. Imports, Metal initialization, name searches, visible updates and indexing are outside these clocks.

Coordinates, category codes and the first expression vector matched on all 12 inputs after conversion to little-endian Float32 and CRC32 comparison. The regression checks cover these arrays only. Other datasets and rendered images can differ.

## Linked cells and genes

| Fixture | Matrix | Focused row (ms) | Ratio |
|---|---|---:|---:|
| Linked H5AD | X | 9.44 / 44.07 | 4.67× |
| Linked H5AD | layers/other | 0.459 / 3.87 | 8.44× |
| Linked H5AD | obsp | 0.994 / 4.77 | 4.79× |
| Linked H5AD | varp | 0.539 / 1.50 | 2.79× |
| Linked Zarr 2 | X | 16.85 / 20.19 | 1.20× |
| Linked Zarr 2 | layers/other | 4.11 / 11.01 | 2.68× |
| Linked Zarr 2 | obsp | 6.80 / 12.32 | 1.81× |
| Linked Zarr 2 | varp | 0.790 / 11.58 | 14.67× |
| Linked Zarr 3 | X | 20.47 / 30.30 | 1.48× |
| Linked Zarr 3 | layers/other | 5.85 / 26.92 | 4.60× |
| Linked Zarr 3 | obsp | 7.91 / 24.08 | 3.05× |
| Linked Zarr 3 | varp | 0.756 / 22.75 | 30.08× |

Each program fetches 11 distinct rows from each stored matrix and densifies the row. All 132 row checksums matched. The same fixed row indices and call order appear in [ann_links.py](../Tests/ann_links.py) and [Harness.swift](../Tests/Harness.swift).

## Native graphics and selection

| Input | Map through draw | Frame | Frame p95 | GPU | Rectangle |
|---|---:|---:|---:|---:|---:|
| Adult heart, full H5AD | 14.65 | 1.50 | 14.84 | 0.816 | 0.586 |
| Adult heart, preview H5AD | 11.34 | 1.57 | 2.43 | 1.21 | 0.319 |
| Heart preview, Zarr 2 | 46.46 | 5.66 | 30.52 | 1.17 | 0.516 |
| Heart preview, Zarr 3 | 52.47 | 1.50 | 5.36 | 1.10 | 0.309 |
| 100k synthetic H5AD | 3.02 | 0.696 | 2.12 | 0.344 | 0.118 |
| 1M synthetic H5AD | 13.25 | 0.666 | 3.27 | 0.431 | 2.02 |
| 10M synthetic H5AD | 80.01 | 2.02 | 7.29 | 1.06 | 7.33 |
| 1M synthetic Zarr 2 | 34.71 | 0.738 | 3.22 | 0.338 | 0.947 |
| 1M synthetic Zarr 3 | 63.14 | 1.20 | 7.50 | 0.377 | 1.17 |
| Linked H5AD | 26.82 | 1.45 | 16.87 | 0.397 | 0.184 |
| Linked Zarr 2 | 28.95 | 0.419 | 0.585 | 0.234 | 0.076 |
| Linked Zarr 3 | 13.97 | 0.448 | 0.673 | 0.216 | 0.122 |

The offscreen Metal test uses 1920 × 1440 pixels at 2× with the default style. After a warm-up, each of 40 pan and zoom samples includes encoding, submission and waiting for completion. GPU time comes from command buffer timestamps. The rectangle clock includes creating a mask and testing all cells, over ten trials. At 750,000 cells or more with small 2D points, a compute pass visits all points and chooses a representative per occupied pixel, giving highlighted cells priority. This differs visually from individual alpha blending. The optional sprite setting and depth-tested 3D path have different costs. Each measured sample changes zoom, which invalidates the reusable grid. These measurements exclude the compositor, display refresh, text and side panels.

For short pans at fixed scale, the grid extends up to 192 pixels outside each edge. Camera translation is rounded to 1/256 pixel. A crop can be reused if the subpixel offset and point priorities are unchanged and the whole viewport fits. [GridCheck.swift](../Tests/GridCheck.swift) compares cached and freshly rendered images byte for byte across 25 cases covering translations, zoom, focus, selection, color, invalid coordinates and overlaps.

Seven additional 10-million-point arrays test a 256-edge lasso. A parallel all-edge baseline took 1,294.98 ms and the banded NEON implementation took **44.94 ms**. The masks were compared byte for byte each time. Nearest-point lookup took 4.94 ms. This baseline is the original Cellglass method. [GeometryCheck.c](../Tests/GeometryCheck.c) also verifies crossed polygons, degenerate edges, exact vertices, missing positions, masks and focus against scalar code.

### Optional local indexing and search

The full heart index built in 24.57 s and occupied 3.3 GB. It contains a derivative copy of the matrix values in the Mac's Caches folder. Ten distinct indexed reads after reopening, checked against the original matrix, took a median of 4.74 ms. Search over 32,383 feature names and IDs took 0.973 ms per query, p95 1.75 ms across 300 queries. [See the exact queries](../Tests/Harness.swift). These tests have no AnnZarro counterpart.

## Process memory

| Input | Cellglass (MiB) | AnnZarro (MiB) |
|---|---:|---:|
| Adult heart, full H5AD | 177.7 | 795.7 |
| Adult heart, preview H5AD | 29.6 | 116.0 |
| Heart preview, Zarr 2 | 42.0 | 120.2 |
| Heart preview, Zarr 3 | 37.4 | 107.8 |
| 100k synthetic H5AD | 19.9 | 80.7 |
| 1M synthetic H5AD | 36.0 | 104.9 |
| 10M synthetic H5AD | 205.9 | 330.5 |
| 1M synthetic Zarr 2 | 54.6 | 150.5 |
| 1M synthetic Zarr 3 | 47.3 | 161.8 |
| Linked H5AD | 21.5 | 86.2 |
| Linked Zarr 2 | 23.1 | 89.3 |
| Linked Zarr 3 | 20.4 | 85.2 |

Each figure is the high-water RSS returned by getrusage on macOS in a separate process for one dataset. The Cellglass process includes offscreen rendering and the AnnZarro reader process includes Python imports. The browser UI, other processes, driver allocations and system file cache are outside this measure. Allocations shared with the GPU may be accounted differently by macOS. These are process measurements, with no claim about whole-system memory, battery life or every dataset.

## Reproduce

From the [project directory](../README.md) on an Apple Silicon Mac with a logged-in graphical session, follow the build prerequisites and run

~~~sh
Tests/prepare.sh env scale heart chromium
Tests/run.sh unit ui
Tests/benchmark.sh
~~~

The optional network checks run with **Tests/run.sh network**. They validate map counts and checksums for [all 52 entries](catalog-checks.json), including overlapping subsets, and exercise full download, corruption rejection and resume on a smaller dataset. They do not download every full matrix. The synthetic files and browser test profile stay under the project's ignored .work directory. Reproduction needs several GB for fixtures, the browser and the 2.95 GB source file, plus space for a temporary index. The report generator checks the expected trials and array digests and preserves measured losses.
