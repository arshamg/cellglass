# Cellglass

A native, read-only single-cell atlas explorer for **Apple silicon Macs running macOS 15 or later**. Cellglass runs without Homebrew, Python, a browser, a local server or an account.

**[Download Cellglass 1.0 for Mac](https://github.com/arshamg/cellglass/releases/download/v1.0.0/Cellglass-macOS-arm64.zip)** · [Installation and checksum](https://github.com/arshamg/cellglass/releases/tag/v1.0.0) · [Benchmarks](Docs/Performance.md) · [Website](https://arshamg.com/cellglass)

The app is ad hoc signed and has not been notarized by Apple. Verify the download before opening it.

![Cellglass showing all published coordinates of the adult human heart atlas](Docs/Cellglass.png)

## First minute

1. Launch Cellglass. The adult heart preview opens offline with all **486,134** positions. Click a legend entry to focus a cell type. Double-click the plot to reset.
2. Press **⌘D** to pin the annotation view, then **⌘F** and enter a gene such as **TTN**. Click the gene or press Return. Drag or zoom either view to move both.
3. Pin several genes in the inspector and choose **Compare by cell type**. Switch between the heatmap and dot plot. Hover to read a value and click a row to color the map. Color is scaled independently for each gene. Dot size shows the fraction of finite values that are nonzero.
4. Press **⌘B** to open the collection browser. Choose **Lung Cell Atlas → Full atlas → Map** to see all 2,282,447 positions using about 19.6 MB of transfer. Choose **Download** for the original 21.86 GB file with all gene values. The collection view shows file sizes before transfer.
5. Choose **PCA 3D** in the map menu when the dataset includes at least three coordinates. Drag to turn and hold ⌘ while dragging to pan. The small axis indicator follows the view. The third dimension comes from the file. [See the PCA view](Docs/PCA.png).

![Matched annotation and gene panels with a heatmap of pinned features](Docs/Compare.png)

## Open your own data

Drop a local AnnData **.h5ad** file or **.zarr** directory onto a window, use **⌘O**, or use Finder’s *Open With* menu. **⌘N** opens another window. Selections and colors are independent across windows. The app reads the original file in place. Keep it available and unchanged while it is open.

- Cellglass looks for saved numeric coordinates in `obsm`. It prefers UMAP, then t-SNE, PCA and spatial coordinates. Use the map menu to switch layouts. The display settings let you choose individual components.
- Choose **Custom scatter** in the same menu to plot any combination of gene values, numeric cell annotations, coordinate components and row number. If there is no saved map, the app starts with two numeric annotations when available, falls back to the first gene columns and can use the row number for a single measurement. Each axis has a separate linear scale. The inspector and CSV retain the original displayed values. Cellglass does not calculate or infer an embedding. [See a custom scatter plot](Docs/Scatter.png).
- Dense, CSR and CSC expression matrices are read on demand. Compatible layers appear in the inspector. Cellglass uses `raw/X` if `X` is absent or does not have the right number of rows. Values are displayed as stored, converted to Float32. A log color scale changes the palette mapping only.
- **⌘G** opens a linked gene panel. Click a cell to see its row of expression values. If the file includes a saved gene map in `varm`, this can be a second scatter plot. Other files show a gene list. Choose stored pair matrices in `obsp` or `varp` to color points by a focused row. A gene selection can drive both panels.
- Shift-drag a rectangle, Option-drag a lasso or use the filter control. Combine sets by adding, intersecting or subtracting. Filtering tests actual array values. A 3D brush selects projected points through the volume. Use **⇧⌘0** to frame the result. Selection persists across map changes.
- Use **⇧⌘E** to save selected rows with IDs when present, axis values, group labels and the active field. The heatmap’s export saves counts, means and nonzero fractions for all groups. A group with no finite observations has empty numeric summary fields. **⇧⌘S** exports the active point layer as a 2× PNG. Labels, controls, legends, linked panels and interface overlays are separate from that layer.

| Shortcut | Action |
|---|---|
| ⌘B / ⌘O / ⌘N | Browse collections / open file / new window |
| ⌘1 / ⌘2 | Toggle library / inspector |
| ⌘I | Dataset details and source links |
| ⌘F / ⌘G / ⌘D | Find gene / linked gene panel / paired color views |
| ⌘L | Toggle group names |
| Scroll or pinch / ⌘0 | Zoom around the pointer / fit map |
| ⇧ drag / ⌥ drag | Rectangle / lasso |
| ⌘Z / ⇧⌘Z / ⇧⌘I | Undo / redo / invert selection |
| ⇧⌘0 / ⌘K | Fit / clear selection |
| ⇧⌘S / ⇧⌘E | Save point image / export selected cells |

## Public datasets and privacy

The catalog contains **52 entries** from the [Human Lung Cell Atlas](https://cellxgene.cziscience.com/collections/6f6d381a-7701-4781-935c-db10d30de293), [Heart Cell Atlas](https://cellxgene.cziscience.com/collections/b52eb423-5d0d-4645-b217-e1c6d38b2e72), [Tabula Sapiens](https://cellxgene.cziscience.com/collections/e5f58829-1a66-40b5-a624-9046778e74f5) and [Human Retina Atlas](https://cellxgene.cziscience.com/collections/af893e86-8e9f-41f1-a474-ef05359b1fb7). Some are subsets of larger atlases, so adding their sizes would count some cells multiple times. The [catalog checks](Docs/catalog-checks.json) list the transferred bytes and coordinate and annotation checksums for every map.

- The bundled [adult heart excerpt](Resources/Credits.txt) uses the published UMAP, first three PCA components, selected annotations and 24 genes. It substitutes sequential identifiers. The original H5AD has 32,383 features.
- **Map** downloads compressed coordinate and annotation ranges directly from the versioned CZ CELLxGENE asset. The app verifies the server's byte ranges and ETag. These lightweight maps have sequential row numbers. Gene measurements and original IDs are available by opening the full file.
- **Download** retrieves the complete public H5AD. Four bounded range requests run concurrently. A paused or interrupted transfer retains a contiguous prefix. Resume it in the collection browser. Cellglass rereads the saved prefix, validates the final multipart checksum and moves the finished file into place. The menu beside **Resume** reveals the partial file or moves it to the Trash. There is a 1 GB free-space allowance. A full download started from the corresponding preview retains the camera and selection when the UMAP rows match exactly.
- Files you open stay local. There is no analytics service or upload endpoint. The app contacts the publisher on explicit download requests. External citation links open in the default browser. The Mac records local recent-file paths. Downloads live in `~/Library/Application Support/Cellglass/Atlases/` and work offline. Use **Show in Finder** to manage saved files.
- **Index genes** is optional for compatible CSR H5AD layers. It makes a local copy of values in `~/Library/Caches/com.arshamg.cellglass/Columns/`. Consider the storage cost and your data-handling rules before enabling it. The source is unchanged. Remove the index in Dataset Details. The OS can purge caches.

![The published Human Lung Cell Atlas map with 2,282,447 cells](Docs/Lung.png)

## Performance and limits

[Read the measurements and methodology](Docs/Performance.md) or inspect [every trial](Docs/measurements.json). The report separates data access, rendering, window startup, panning and process memory. Results are specific to the tested Mac, datasets and AnnZarro build.

Cellglass uses AppKit, SwiftUI and MetalKit. The data engine is Swift and C with ARM NEON, Accelerate, hardware CRC32C and Grand Central Dispatch. Page-aligned buffers are shared with Metal. Suitable uncompressed HDF5 coordinates are mapped directly. Compatible compressed HDF5 chunks are decoded concurrently. Other supported layouts use the standard HDF5 reader. The app caches recently accessed vectors and keeps the expression matrix on disk. Each window redraws on demand.

For small 2D marks on maps of at least 750,000 points, the fast Metal path projects every point into a grid with up to 192 extra pixels on each edge. A short whole-pixel pan can reuse the grid. Zoom, changes in subpixel alignment, and changes to point priority rebuild it. Camera translation in this path is rounded to 1/256 pixel. Selected cells and nonzero expression get priority where points overlap. Enable **Display settings → Blend individual points** for individual alpha blending. Selection, summaries and CSV export always operate on the original rows. The 3D renderer uses orthographic projection with a depth buffer.

The tested scale is 10 million points. The reader has a 120-million-point guard, which is not a capacity guarantee. The annotation viewer accepts up to 8,192 categories per field. The app reads common local little-endian C-order Zarr 2 and 3 stores, including standard indexed shards, Blosc, Zstd, zlib, gzip and uncompressed chunks. The per-chunk limit is 256 MiB. Custom filters, arbitrary cloud Zarr URLs, analysis pipelines and AnnZarro sessions are outside this build. The app is for research visualization. Dataset interpretation and any scientific conclusions remain with the reader.

## Build and verify

On an Apple Silicon Mac, install Apple’s Command Line Tools or Xcode, a Swift 6.1 or later compiler and the Homebrew build dependencies. The release uses an arm64 macOS 15 deployment target. The first build fetches two pinned source archives for libdeflate and C-Blosc and checks their SHA-256 digests. Installed HDF5, libaec, zstd and lz4 static libraries are linked at build time. When the full Metal toolchain is available, the build also compiles the shaders ahead of time. Otherwise Metal compiles the bundled source on first use and shares the pipelines across the process.

~~~sh
brew install cmake hdf5 libaec zstd lz4
./build.sh
open dist/Cellglass.app
~~~

**Tools/package.sh** builds the app, checks for non-system dynamic dependencies, signs locally and verifies an unpacked copy of the ZIP. The release includes a SHA-256 sidecar. Run these commands from this directory.

~~~sh
Tools/package.sh
(cd dist && shasum -a 256 -c Cellglass-macOS-arm64.zip.sha256)
~~~

Tests are separate from the product. Use a recent version of `uv` with system certificate support to prepare an isolated Python 3.12 environment with pinned tools. The small suite exercises HDF5, Zarr, selection, comparisons against HDF5 itself, and native code under AddressSanitizer and UndefinedBehaviorSanitizer.

~~~sh
Tests/prepare.sh env small
Tests/run.sh unit
~~~

For the full comparison use a graphical session. The next commands download the full heart atlas and Chromium testing binaries, generate local test fixtures, open temporary native and browser windows, and run a loopback-only AnnZarro server against the fixtures. Allow about 12 GB of free space. Browser and native tests use isolated state. The comparison uses the official package’s in-process readers and browser interface.

~~~sh
Tests/prepare.sh env scale heart chromium
Tests/run.sh unit ui network
Tests/benchmark.sh
~~~

The `ui` suite checks the Metal cache against 25 independently recomputed images pixel for pixel. The optional `network` suite tests all 52 map previews and a smaller original dataset, with a damaged file and a restarted transfer. [Tools/make_preview.py](Tools/make_preview.py) reproduces the offline excerpt from the pinned full file. [Tools/catalog.py](Tools/catalog.py) and [Tools/preview_index.py](Tools/preview_index.py) build the catalog metadata. Source credits and license notices ship in the app’s Help menu.

