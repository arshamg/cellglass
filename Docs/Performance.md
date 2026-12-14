# Cellglass and AnnZarro

Report generated on 2026-12-13. Window and drag trials date from 2026-12-12 through 2026-12-13. All tests ran on an Apple M4 Max with 14 CPU cores, 36 GiB of unified memory and macOS 15.7.4. The reference was the published [AnnZarro 0.9.3](https://pypi.org/project/annzarro/0.9.3/) Python package with its own browser UI. [All trials and checksums](measurements.json) and [the benchmark scripts](../Tests/benchmark.sh) are included.

**When alternating the order of the two readers, Cellglass had the lower median in 36 of 36 cases.** Each trial includes an independent check of coordinates, category codes and the first gene. The [additional run under changing system load](Loaded.md) captured slower results and reversals in several file reads. This is why the interleaved measurements are included.

In the separate sequential suite on this Mac, Cellglass had the lower median in 12 of 12 map loads, 12 of 12 first gene lookups, 12 of 12 repeated lookups and 12 of 12 focused-row cases. These are separate reader operations. Scroll down for window opening and panning, which include UI work and have different timing boundaries.

Times are medians in milliseconds unless stated otherwise. Each paired result gives **Cellglass / AnnZarro**. Multipliers divide the AnnZarro time by the Cellglass time. Both programs read the same files locally, sequentially, with warm filesystem caches. Neither app uses a prebuilt gene index in these comparisons. Results can vary with machine, storage, power state, competing work, display, file encoding, and data distribution.

## Opening a window

The window and drag tables use one set of samples. The [additional run](Loaded.md) shares these samples in the original release and records separate runs of the readers, offscreen rendering, search, selection and indexing. Measurements of continuous panning below are offscreen.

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

## Interleaved reader measurements

| Input | Map (ms) | Ratio | First gene (ms) | Ratio | Same gene (ms) | Ratio |
|---|---:|---:|---:|---:|---:|---:|
| Adult heart, full H5AD | 2.03 / 23.82 | 11.72× | 615.47 / 12,784.65 | 20.77× | 0.0024 / 0.417 | 172.59× |
| Adult heart, preview H5AD | 1.82 / 21.38 | 11.76× | 1.12 / 8.05 | 7.17× | 0.0012 / 0.086 | 70.15× |
| Heart preview, Zarr 2 | 4.71 / 28.43 | 6.03× | 1.97 / 5.43 | 2.76× | 0.0014 / 0.122 | 86.33× |
| Heart preview, Zarr 3 | 4.12 / 35.61 | 8.65× | 2.20 / 9.09 | 4.13× | 0.0012 / 0.131 | 108.83× |
| 100k synthetic H5AD | 0.434 / 1.86 | 4.28× | 0.152 / 0.560 | 3.68× | 0.0011 / 0.063 | 59.74× |
| 1M synthetic H5AD | 1.38 / 3.34 | 2.43× | 0.515 / 1.08 | 2.10× | 0.0011 / 0.092 | 80.44× |
| 10M synthetic H5AD | 7.78 / 11.42 | 1.47× | 2.65 / 4.33 | 1.64× | 0.0018 / 0.125 | 70.62× |
| 1M synthetic Zarr 2 | 5.01 / 21.72 | 4.34× | 2.05 / 4.71 | 2.30× | 0.0015 / 0.122 | 82.37× |
| 1M synthetic Zarr 3 | 4.56 / 26.05 | 5.72× | 2.39 / 7.46 | 3.12× | 0.0015 / 0.120 | 77.74× |
| Linked H5AD | 1.00 / 6.39 | 6.37× | 0.288 / 0.799 | 2.77× | 0.0011 / 0.079 | 74.04× |
| Linked Zarr 2 | 4.27 / 24.03 | 5.63× | 1.13 / 4.30 | 3.79× | 0.0012 / 0.122 | 104.21× |
| Linked Zarr 3 | 3.12 / 32.61 | 10.44× | 1.08 / 7.76 | 7.18× | 0.0011 / 0.118 | 103.01× |

The [paired test](../Tests/paired.py) keeps one [native process](../Tests/Paired.swift) and one AnnZarro process alive. Each opens a fresh reader per trial. Each dataset has a warm-up pair followed by eight measured pairs, or four for the full heart file. The medians cover 92 pairs across the suite and exclude the 12 warm-ups. Cellglass goes first in half the pairs. Import costs, per-pair communication and feature-name loading are outside these clocks. Timers cover the same operations as below. The report checks both readers against the stored checksums for every pair including warm-up. Ratios compare the two medians. Results do not imply that every trial was faster.

## Sequential reader measurements

| Input | Cells | Map (ms) | Ratio | First gene (ms) | Ratio | Same gene (ms) | Ratio |
|---|---:|---:|---:|---:|---:|---:|---:|
| Adult heart, full H5AD | 486,134 | 2.90 / 25.56 | 8.80× | 780.78 / 13,240.69 | 16.96× | 0.0026 / 0.202 | 78.37× |
| Adult heart, preview H5AD | 486,134 | 2.05 / 27.75 | 13.52× | 1.20 / 10.28 | 8.56× | 0.0013 / 0.193 | 154.63× |
| Heart preview, Zarr 2 | 486,134 | 4.65 / 27.42 | 5.90× | 2.03 / 5.40 | 2.66× | 0.0015 / 0.109 | 70.54× |
| Heart preview, Zarr 3 | 486,134 | 4.82 / 33.95 | 7.04× | 2.27 / 8.66 | 3.81× | 0.0013 / 0.121 | 96.66× |
| 100k synthetic H5AD | 100,000 | 0.496 / 2.84 | 5.72× | 0.164 / 0.753 | 4.60× | 0.0014 / 0.100 | 72.45× |
| 1M synthetic H5AD | 1,000,000 | 1.36 / 3.98 | 2.92× | 0.551 / 1.18 | 2.14× | 0.0014 / 0.109 | 76.70× |
| 10M synthetic H5AD | 10,000,000 | 7.68 / 15.24 | 1.98× | 2.90 / 5.64 | 1.94× | 0.0024 / 0.170 | 70.38× |
| 1M synthetic Zarr 2 | 1,000,000 | 5.25 / 20.58 | 3.92× | 2.09 / 4.58 | 2.19× | 0.0015 / 0.113 | 73.54× |
| 1M synthetic Zarr 3 | 1,000,000 | 4.61 / 24.52 | 5.32× | 2.24 / 6.87 | 3.07× | 0.0016 / 0.111 | 69.98× |
| Linked H5AD | 100,000 | 0.925 / 5.83 | 6.31× | 0.281 / 0.730 | 2.60× | 0.0011 / 0.062 | 55.37× |
| Linked Zarr 2 | 100,000 | 4.05 / 23.62 | 5.83× | 1.08 / 4.31 | 4.00× | 0.0013 / 0.109 | 81.74× |
| Linked Zarr 3 | 100,000 | 2.78 / 31.55 | 11.34× | 1.04 / 8.00 | 7.68× | 0.0012 / 0.128 | 105.59× |

The full dataset is the [adult heart atlas](https://doi.org/10.1038/s41586-020-2797-4) from [CZ CELLxGENE](https://cellxgene.cziscience.com/collections/b52eb423-5d0d-4645-b217-e1c6d38b2e72). It is a 2,953,098,273-byte gzip-compressed CSR H5AD with 32,383 features. The bundled viewer excerpt retains every position and 24 genes in CSC. Synthetic H5AD inputs have two stored coordinates, two categorical fields, and a 256-column CSC matrix with eight values per row. The linked fixture also has synthetic square matrices, a CSR layer and gene coordinates. Zarr variants use AnnData's default codecs. See [fixtures.py](../Tests/fixtures.py) and [zarr_cases.py](../Tests/zarr_cases.py).

Each trial creates a fresh reader. The full heart file uses three trials and every other input uses seven. The map clock includes opening metadata, fetching X_umap and cell_type codes and labels. Cellglass also computes bounds and label positions. AnnZarro's reader returns its own metadata, which can include more information. No rendering or HTTP is included. Feature-name reading in Cellglass is separately recorded. Both gene clocks read column zero, then repeat the same request using the same reader. The native repeat can return an immutable cached buffer. The apps do different amounts of copying. The reference calls [the installed readers](../Tests/ann_reference.py) in process. Imports, Metal initialization, name searches, visible updates and indexing are outside these clocks.

Coordinates, category codes and the first expression vector matched on all 12 inputs after conversion to little-endian Float32 and CRC32 comparison. The regression checks cover these arrays only. Other datasets and rendered images can differ.

## Linked cells and genes

| Fixture | Matrix | Focused row (ms) | Ratio |
|---|---|---:|---:|
| Linked H5AD | X | 1.49 / 19.23 | 12.92× |
| Linked H5AD | layers/other | 0.167 / 1.59 | 9.50× |
| Linked H5AD | obsp | 0.285 / 1.99 | 6.99× |
| Linked H5AD | varp | 0.102 / 0.666 | 6.52× |
| Linked Zarr 2 | X | 1.14 / 6.30 | 5.51× |
| Linked Zarr 2 | layers/other | 0.659 / 4.61 | 6.99× |
| Linked Zarr 2 | obsp | 0.753 / 5.37 | 7.13× |
| Linked Zarr 2 | varp | 0.105 / 4.54 | 43.02× |
| Linked Zarr 3 | X | 1.24 / 9.52 | 7.68× |
| Linked Zarr 3 | layers/other | 0.580 / 7.63 | 13.15× |
| Linked Zarr 3 | obsp | 1.30 / 9.27 | 7.11× |
| Linked Zarr 3 | varp | 0.126 / 7.32 | 58.19× |

Each program fetches 11 distinct rows from each stored matrix and densifies the row. All 132 row checksums matched. The same fixed row indices and call order appear in [ann_links.py](../Tests/ann_links.py) and [Harness.swift](../Tests/Harness.swift).

## Native graphics and selection

| Input | Map through draw | Frame | Frame p95 | GPU | Rectangle |
|---|---:|---:|---:|---:|---:|
| Adult heart, full H5AD | 3.89 | 0.949 | 1.10 | 0.761 | 0.092 |
| Adult heart, preview H5AD | 3.06 | 0.911 | 1.00 | 0.769 | 0.087 |
| Heart preview, Zarr 2 | 5.76 | 0.960 | 1.21 | 0.766 | 0.071 |
| Heart preview, Zarr 3 | 5.82 | 0.945 | 1.08 | 0.772 | 0.073 |
| 100k synthetic H5AD | 0.938 | 0.341 | 0.465 | 0.207 | 0.028 |
| 1M synthetic H5AD | 3.08 | 0.391 | 0.510 | 0.274 | 0.122 |
| 10M synthetic H5AD | 18.40 | 1.09 | 1.32 | 0.905 | 0.835 |
| 1M synthetic Zarr 2 | 6.30 | 0.394 | 0.677 | 0.280 | 0.135 |
| 1M synthetic Zarr 3 | 5.67 | 0.402 | 0.605 | 0.277 | 0.121 |
| Linked H5AD | 1.29 | 0.339 | 0.534 | 0.205 | 0.030 |
| Linked Zarr 2 | 4.57 | 0.329 | 0.555 | 0.204 | 0.030 |
| Linked Zarr 3 | 3.20 | 0.340 | 0.566 | 0.206 | 0.031 |

The offscreen Metal test uses 1920 × 1440 pixels at 2× with the default style. After a warm-up, each of 40 pan and zoom samples includes encoding, submission and waiting for completion. GPU time comes from command buffer timestamps. The rectangle clock includes creating a mask and testing all cells, over ten trials. At 750,000 cells or more with small 2D points, a compute pass visits all points and chooses a representative per occupied pixel, giving highlighted cells priority. This differs visually from individual alpha blending. The optional sprite setting and depth-tested 3D path have different costs. Each measured sample changes zoom, which invalidates the reusable grid. These measurements exclude the compositor, display refresh, text and side panels.

For short pans at fixed scale, the grid extends up to 192 pixels outside each edge. Camera translation is rounded to 1/256 pixel. A crop can be reused if the subpixel offset and point priorities are unchanged and the whole viewport fits. [GridCheck.swift](../Tests/GridCheck.swift) compares cached and freshly rendered images byte for byte across 25 cases covering translations, zoom, focus, selection, color, invalid coordinates and overlaps.

### Continuous panning offscreen

| Input | Cells | Reuses out of 120 | Frame | Frame p95 | Force grid rebuild | Ratio |
|---|---:|---:|---:|---:|---:|---:|
| 1M synthetic H5AD | 1,000,000 | 118 | 0.295 | 0.475 | 0.385 | 1.31× |
| Tabula Sapiens | 1,136,218 | 118 | 0.306 | 0.417 | 0.414 | 1.35× |
| Human Lung Cell Atlas | 2,282,447 | 118 | 0.308 | 0.530 | 0.495 | 1.61× |
| 10M synthetic H5AD | 10,000,000 | 118 | 0.324 | 0.524 | 1.04 | 3.20× |

[GridTiming.swift](../Tests/GridTiming.swift) translates each view by four physical pixels per step at fixed zoom, using a 1744 × 1384 target. All 480 normal frames matched forced rebuilds byte for byte, including steps that crossed the grid boundary. For the control, an extra draw with a different subpixel alignment invalidates the grid before the timed render. Both paths use the same code on the same GPU. The two measured draws alternate order and each includes waiting for GPU completion. The extra draw, readback and comparisons are outside the clock. This ratio compares two paths in Cellglass. It does not measure the window server, sustained display rate or AnnZarro. Run the network checks before the benchmark to include the two public Zarr maps.

### Point selection

Seven additional 10-million-point arrays test a 256-edge lasso. A parallel all-edge baseline took 202.31 ms and the banded NEON implementation took **4.25 ms**. The masks were compared byte for byte each time. Nearest-point lookup took 0.607 ms. This baseline is the original Cellglass method. [GeometryCheck.c](../Tests/GeometryCheck.c) also verifies crossed polygons, degenerate edges, exact vertices, missing positions, masks and focus against scalar code.

### Optional local indexing and search

The full heart index built in 6.64 s and occupied 3.3 GB. It contains a derivative copy of the matrix values in the Mac's Caches folder. Ten distinct indexed reads after reopening, checked against the original matrix, took a median of 0.443 ms. Search over 32,383 feature names and IDs took 0.434 ms per query, p95 0.565 ms across 300 queries. [See the exact queries](../Tests/Harness.swift). These tests have no AnnZarro counterpart.

## Process memory

| Input | Cellglass (MiB) | AnnZarro (MiB) |
|---|---:|---:|
| Adult heart, full H5AD | 189.6 | 773.9 |
| Adult heart, preview H5AD | 32.0 | 155.3 |
| Heart preview, Zarr 2 | 40.5 | 123.7 |
| Heart preview, Zarr 3 | 35.3 | 123.4 |
| 100k synthetic H5AD | 20.3 | 87.0 |
| 1M synthetic H5AD | 37.7 | 138.1 |
| 10M synthetic H5AD | 195.2 | 349.2 |
| 1M synthetic Zarr 2 | 63.5 | 149.1 |
| 1M synthetic Zarr 3 | 50.0 | 156.1 |
| Linked H5AD | 21.8 | 82.1 |
| Linked Zarr 2 | 21.3 | 87.3 |
| Linked Zarr 3 | 21.1 | 87.0 |

Each figure is the high-water RSS returned by getrusage on macOS in a separate process for one dataset. The Cellglass process includes offscreen rendering and the AnnZarro reader process includes Python imports. The browser UI, other processes, driver allocations and system file cache are outside this measure. Allocations shared with the GPU may be accounted differently by macOS. These are process measurements, with no claim about whole-system memory, battery life or every dataset.

## Reproduce

From the [project directory](../README.md) on an Apple Silicon Mac with a logged-in graphical session, follow the build prerequisites and run

~~~sh
Tests/prepare.sh env scale heart chromium
Tests/run.sh unit ui
Tests/benchmark.sh
~~~

Run **Tests/run.sh network** between the unit tests and the benchmark to include the public maps in the panning test. These optional checks validate map counts and checksums for [all 52 entries](catalog-checks.json), including overlapping subsets, and exercise full download, corruption rejection and resume on a smaller dataset. They do not download every full matrix. The synthetic files and browser test profile stay under the project's ignored .work directory. Reproduction needs several GB for fixtures, the browser and the 2.95 GB source file, plus space for a temporary index. The report generator checks the expected trials and array digests and preserves measured losses.
