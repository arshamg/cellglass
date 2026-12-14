import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum PointerMode: String,CaseIterable {
    case pan="Pan", box="Rectangle", lasso="Lasso"
    var icon: String { switch self { case .pan:return "hand.draw"; case .box:return "rectangle.dashed"; case .lasso:return "lasso" } }
}
enum InspectorMode: String, CaseIterable { case fields="Annotations", genes="Genes" }
enum Modal: String, Identifiable { case library, help, about, scatter; var id:String { rawValue } }

final class Viewport: ObservableObject {
    @Published var camera=Camera()
    @Published var moving=false
    private var settle: DispatchWorkItem?
    var plotSize=CGSize(width:960,height:780)
    func change(_ view:Camera) {
        moving=true; camera=view
        settle?.cancel()
        let item=DispatchWorkItem { [weak self] in self?.moving=false }
        settle=item
        DispatchQueue.main.asyncAfter(deadline:.now()+0.13,execute:item)
    }
    func zoom(_ factor:Float) {
        var view=camera
        view.zoom=min(2000,max(0.25,camera.zoom*factor))
        change(view)
    }
    func fit() { settle?.cancel(); moving=false; camera=Camera() }
}

struct HeatRow: Identifiable {
    let feature: Feature
    let means: [Double], fractions: [Double]
    let counts:[Int32]
    let span: Double
    var id: Int { feature.id }
}

struct Probe {
    let index: Int
    var name: String?
}

final class FileLane {
    // One HDF5 owner. This object is never dereferenced by a view.
    private static let shared=DispatchQueue(label:"com.cellglass.documents",qos:.userInitiated)
    let queue=FileLane.shared
    var reader: Reader?
}

final class Explorer: ObservableObject {
    let lane=FileLane()
    let viewport=Viewport()
    let geneViewport=Viewport()
    @Published var showLinks=false
    @Published var linked:GeneViewData?
    @Published var geneMapKey=""
    @Published var geneSource=GeneSource.profile
    @Published var cellPair:String?
    @Published var geneCursor:Int?
    @Published var readingLinks=false
    var linkToken:StopFlag?
    let downloads:Downloads
    var didOpen:((URL)->Void)?
    var newWindow:((URL)->Void)?
    let gpu: GPU?
    @Published var current: Manifest?
    @Published var map: Embedding?
    @Published var color: Coloring?
    @Published var grouping: Coloring?
    @Published var comparison: Coloring?
    @Published var selection: Selection? {
        didSet {
            if heatSelected && oldValue !== selection {heatSelected=false;heat=[];showHeat=false}
        }
    }
    @Published var selectionMode=SelectionMode.replace
    private var previous=[SelectionSnapshot]()
    private var next=[SelectionSnapshot]()
    @Published var selectionCount=0
    @Published var selectedCounts: [Int]=[]
    @Published var focus: Int?
    @Published var tool=PointerMode.pan
    @Published var style=Style()
    @Published var panel=InspectorMode.fields
    @Published var showSources=true
    @Published var showInspector=true
    @Published var sheet: Modal?
    @Published var filterCollection: Collection?
    @Published var busy: String?
    @Published var progress=0.0
    @Published var error: String?
    @Published var status=""
    @Published var features=[Feature]()
    private var lookup=FeatureLookup([])
    private(set) var results=[Int]()
    private(set) var resultsVersion=0
    @Published var search="" { didSet {
        guard oldValue != search else {return}
        results=lookup.matches(search);resultsVersion &+= 1
    } }
    func axisMatches(_ query:String)->[Int] {query.isEmpty ? resultsForAll():lookup.matches(query)}
    private func resultsForAll()->[Int] {search.isEmpty ? results:Array(features.indices)}
    private func install(_ list:[Feature],index:FeatureLookup) {
        lookup=index;results=index.matches(search);resultsVersion &+= 1;features=list
    }
    @Published var layer=""
    @Published var indexPresent=false
    var indexPlan:IndexPlan? { current?.indexPlans[layer] }
    func confirmIndex() {
        guard let plan=indexPlan else {return}
        let remove=plan.present
        let alert=NSAlert()
        alert.messageText=remove ? "Remove local gene index?" : "Index genes in \(title)?"
        alert.informativeText=remove
          ? "This frees \(plan.size) of local storage. The original H5AD and its values stay intact."
          : "Creates a local copy of the values in \(plan.matrix) for faster gene switching. Allow up to \(plan.estimate) in this Mac’s Caches folder. The original H5AD is unchanged. You can remove this copy in Dataset Details."
        alert.addButton(withTitle:remove ? "Remove Index":"Create Index")
        alert.addButton(withTitle:"Cancel")
        if alert.runModal() == .alertFirstButtonReturn { updateIndex(remove:remove) }
    }
    func updateIndex(remove:Bool) {
        guard let plan=indexPlan else {return}
        let token=start(remove ? "Removing index":"Indexing genes")
        lane.queue.async { [self] in
            guard let r=lane.reader else {return}
            do {
                try token.check()
                if remove {try r.discardIndex(plan.matrix)}
                else {
                    try r.buildIndex(plan.matrix,token:token) { t in
                        DispatchQueue.main.async {if self.work===token {self.progress=t}}
                    }
                }
                DispatchQueue.main.async {
                    self.complete(token) {
                        self.indexPresent=plan.present
                        self.notice(remove ? "Removed local index":"Gene index ready · "+plan.size)
                    }
                }
            } catch {fail(error,token)}
        }
    }
    @Published var pinned=[Feature]()
    @Published var probe: Probe?
    @Published var heat=[HeatRow]()
    @Published var showHeat=false
    @Published var heatSelected=false
    @Published var dotPlot=false
    @Published var recents=[URL]()
    @Published var activeDrop=false
    private var work:StopFlag?
    private var probeGeneration=0
    private var selectionID=UUID()
    private var noticeID=0
    private var loadID=UUID()
    private var recentKey="recentAtlases"
    private let defaults=UserDefaults.standard

    init(downloads:Downloads=Downloads()) {
        self.downloads=downloads
        do { gpu=try GPU.shared.get() } catch { gpu=nil; self.error=error.localizedDescription }
        #if !CAPTURE && !LATENCY && !WINDOW_TEST
        refreshRecents()
        #endif
    }
    func refreshRecents() {
        recents=(defaults.stringArray(forKey:recentKey) ?? []).map { URL(fileURLWithPath:$0) }
    }
    func dispose() {
        cancel();linkToken?.cancel()
        lane.queue.async { [lane] in lane.reader=nil }
    }
    var isExample: Bool { current?.url.path==Library.example.path }
    var mapPreview: Entry? {
        guard let url=current?.url,url.pathExtension=="zarr",let item=Library.record(url) else {return nil}
        return item
    }
    var title: String { current.map{Library.title($0.url)} ?? "Cellglass" }
    var canCompare: Bool { map != nil && color != nil }
    func notice(_ message:String) {
        noticeID+=1; let id=noticeID
        status=message
        DispatchQueue.main.asyncAfter(deadline:.now()+3) { [weak self] in
            if let self,self.noticeID==id { self.status="" }
        }
    }
    func cancel() { work?.cancel(); work=nil; busy=nil; progress=0 }
    func start(_ message:String) -> StopFlag {
        cancel()
        let t=StopFlag(); work=t; busy=message; progress=0
        return t
    }
    func complete(_ token:StopFlag,_ result: ()->Void) {
        guard token===work else { return }
        work=nil; busy=nil; progress=0; result()
    }
    func fail(_ error:Error, _ token:StopFlag) {
        DispatchQueue.main.async {
            self.complete(token) { self.error=error.localizedDescription }
        }
    }

    func openPanel() {
        let panel=NSOpenPanel()
        panel.title="Open an atlas"
        panel.prompt="Open"
        panel.canChooseFiles=true; panel.canChooseDirectories=true; panel.allowsMultipleSelection=false
        panel.message="Choose an AnnData .h5ad file or .zarr folder."
        panel.allowedContentTypes=[.h5ad,.zarr,.folder]
        if panel.runModal() == .OK,let url=panel.url { open(url) }
    }
    func open(_ url: URL) {
        guard url.isFileURL else { error="Choose a file or folder on this Mac."; return }
        sheet=nil
        let token=start("Opening \(Library.title(url))")
        // Only carry a selection from a published preview into its own full
        // release, after confirming that every point is in the same row.
        let sourceMap:Embedding? = {
            guard let full=Library.record(url),url==full.destination,
                  full.id==mapPreview?.id || (isExample && full.source == .heart && full.name=="All cells"),
                  let map,map.key=="X_umap",map.depth==nil else {return nil}
            return map
        }()
        let start=ProcessInfo.processInfo.systemUptime
        lane.queue.async { [self] in
            do {
                try token.check()
                let new=try Reader(url:url)
                let loaded=try new.initial(token:token)
                let upgrade=sourceMap.map {old in
                    old.key==loaded.map.key && old.cells==loaded.map.cells &&
                    memcmp(old.xy.pointer,loaded.map.xy.pointer,old.cells*8)==0
                } ?? false
                try token.check()
                // Commit the reader only on a successful, still current load.
                var committed=false
                DispatchQueue.main.sync {
                    self.complete(token) {
                        committed=true; loadID=UUID()
                        current=loaded.info; map=loaded.map; color=loaded.color; layer=loaded.info.matrix
                        indexPresent=indexPlan?.present ?? false
                        grouping=loaded.color.isCategorical ? loaded.color : nil
                        resetLinks()
                        comparison=nil; panel = .fields; install([],index:FeatureLookup([])); pinned=[]; search=""
                        heat=[]; showHeat=false; focus=nil; tool = .pan
                        if upgrade {
                            clearProbe();selectionID=UUID();selectedCounts=[];recount()
                        } else {clearSelection(forget:true); viewport.fit()}
                        #if !CAPTURE && !LATENCY && !WINDOW_TEST
                        if url.path != Library.example.path && Library.record(url)==nil {
                            NSDocumentController.shared.noteNewRecentDocumentURL(url)
                            refreshRecents()
                            recents=Array(([url]+recents.filter{$0.path != url.path}).prefix(8))
                            defaults.set(recents.map(\.path),forKey:recentKey)
                        }
                        #endif
                        didOpen?(url)
                        let ms=Int((ProcessInfo.processInfo.systemUptime-start)*1000)
                        notice(upgrade ? "Full file loaded · View and selection kept":"Map loaded in \(ms) ms")
                    }
                }
                guard committed else { return }
                lane.reader=new
                let id=loaded.map.id
                do {
                    let list=try new.features()
                    let lookup=FeatureLookup(list)
                    DispatchQueue.main.async {
                        if self.map?.id==id || self.current?.url==url {
                            self.install(list,index:lookup)
                        }
                    }
                } catch {
                    DispatchQueue.main.async {
                        if self.map?.id==id {self.error=error.localizedDescription}
                    }
                }
            } catch { fail(error,token) }
        }
    }

    func library(_ collection:Collection?=nil) {
        filterCollection=collection; downloads.refresh(); sheet = .library
    }
    func chooseMap(_ spec:MapSpec,axes:(Int,Int)=(0,1),z:Int?=nil) {
        setLayout("Reading "+displayMap(spec.key)) { reader,_ in
            try reader.embedding(spec.key,axes:axes,z:z)
        }
    }
    func setLayout(_ message:String,get:@escaping(Reader,StopFlag)throws->Embedding) {
        guard let prior=color else { return }
        let token=start(message),group=grouping
        lane.queue.async { [self] in
            guard let reader=lane.reader else { return }
            do {
                try token.check()
                let m=try get(reader,token)
                try token.check()
                let newGroup=try group.map { try reader.annotation($0.field,map:m) }
                DispatchQueue.main.async {
                    self.complete(token) {
                        self.map=m; self.viewport.fit(); self.grouping=newGroup
                        if m.depth != nil {self.viewport.camera=Camera(yaw:0.44,pitch:-0.28)}
                        if prior.isCategorical {self.color=newGroup}
                        self.comparison=nil;self.recount()
                    }
                }
            } catch { fail(error,token) }
        }
    }
    func annotate(_ key:String) {
        guard let map else { return }
        let token=start("Reading \(displayField(key))")
        lane.queue.async { [self] in
            guard let reader=lane.reader else { return }
            do {
                try token.check()
                let c=try reader.annotation(key,map:map)
                DispatchQueue.main.async {
                    self.complete(token) {
                        self.cellPair=nil
                        self.color=c; self.focus=nil; self.panel = .fields
                        if c.isCategorical {
                            if self.grouping?.field != c.field { self.heat=[]; self.showHeat=false }
                            self.grouping=c
                            self.recount()
                        }
                    }
                }
            } catch { fail(error,token) }
        }
    }

    func show(_ feature:Feature) {
        guard features.indices.contains(feature.id) else { return }
        cellPair=nil; geneCursor=feature.id
        if showLinks, case .pair=geneSource { readLinks() }
        let token=start("Reading \(feature.label)")
        let matrix=layer
        lane.queue.async { [self] in
            guard let reader=lane.reader else { return }
            do {
                try token.check()
                let overlay=try reader.expression([feature.id],layer:matrix,token:token) { t in
                    DispatchQueue.main.async { if token===self.work { self.progress=t } }
                }[0]
                DispatchQueue.main.async {
                    self.complete(token) { self.color=overlay; self.focus=nil; self.panel = .genes }
                }
            } catch { fail(error,token) }
        }
    }
    func setLayer(_ value:String) {
        cancel(); layer=value; indexPresent=indexPlan?.present ?? false; heat=[]; showHeat=false; comparison=nil
        if showLinks, case .profile=geneSource { readLinks() }
        if let id=color?.gene,features.indices.contains(id) { show(features[id]) }
    }
    func pin(_ f:Feature) {
        if let i=pinned.firstIndex(of:f) { pinned.remove(at:i) }
        else if pinned.count<12 { pinned.append(f) }
        else { notice("Choose up to 12 genes."); return }
        heat=[]; showHeat=false
    }
    func summarize(selectedOnly:Bool=false) {
        guard let grouping,!pinned.isEmpty else { return }
        let mask=selectedOnly ? selection:nil
        let token=start("Reading \(pinned.count) columns")
        let selected=pinned, matrix=layer
        lane.queue.async { [self] in
            guard let reader=lane.reader else { return }
            do {
                try token.check()
                let overlays=try reader.expression(selected.map(\.id),layer:matrix,token:token) { t in
                    DispatchQueue.main.async { if token===self.work { self.progress=t } }
                }
                let count=grouping.groups.count
                let rows=zip(selected,overlays).map { feature,c -> HeatRow in
                    var sums=[Double](repeating:0,count:count),nz=[Int32](repeating:0,count:count)
                    var valid=nz
                    glass_sums(c.values.pointer,grouping.values.pointer,mask?.pointer,c.values.count,Int32(count),&sums,&nz,&valid)
                    let means=grouping.groups.map { sums[$0.id]/Double(max(1,valid[$0.id])) }
                    let percent=grouping.groups.map { Double(nz[$0.id])/Double(max(1,valid[$0.id])) }
                    return HeatRow(feature:feature,means:means,fractions:percent,counts:valid,span:max(0.00001,means.map(abs).max() ?? 0))
                }
                DispatchQueue.main.async {
                    self.complete(token) {
                        if self.pinned==selected && (mask==nil || mask===self.selection) {
                            self.heatSelected=mask != nil;self.heat=rows; self.showHeat=true
                        }
                    }
                }
            } catch { fail(error,token) }
        }
    }
    func compare() {
        if comparison != nil { comparison=nil; return }
        guard let c=color else { return }
        closeLinks()
        comparison=c; showInspector=true; focus=nil
        if c.isCategorical && (current?.featureCount ?? 0)>0 {
            panel = .genes
            if let first=pinned.first ?? ((indexPresent || isExample) ? features.first:nil) { show(first) }
        } else if !c.isCategorical, let g=grouping { panel = .fields; color=g; cellPair=nil }
        else if let next=current?.fields.first(where:{$0 != c.field}) { annotate(next) }
        notice("Left view pinned. Change colors on the right.")
    }
    func restoreGroups() {
        cancel()
        cellPair=nil
        if let grouping { color=grouping }
        panel = .fields; focus=nil
    }
    func inspect(_ index:Int) {
        probeGeneration+=1
        let stamp=probeGeneration
        guard let current,index>=0,index<current.count else { return }
        probe=Probe(index:index)
        if let cellPair { showPair(cellPair,index:index) }
        if showLinks, case .profile=geneSource { readLinks() }
        lane.queue.async { [self] in
            let name=try? lane.reader?.name(at:index)
            DispatchQueue.main.async {
                if self.probeGeneration==stamp && self.probe?.index==index { self.probe?.name=name }
            }
        }
    }
    func clearSelection(forget:Bool=false) {
        if forget {previous=[];next=[]}
        else if selection != nil {rememberSelection()}
        selectionID=UUID(); selection=nil; selectionCount=0; selectedCounts=[]; clearProbe()
        selectionMode = .replace
    }
    private func rememberSelection() {
        previous.append(SelectionSnapshot(mask:selection,count:selectionCount))
        while previous.count>10 || previous.reduce(0,{$0+($1.mask?.bytes ?? 0)})>80<<20 {previous.removeFirst()}
        next.removeAll()
    }
    func undoSelection(redo:Bool=false) {
        guard let snapshot=redo ? next.popLast():previous.popLast() else {return}
        let state=SelectionSnapshot(mask:selection,count:selectionCount)
        if redo {previous.append(state)} else {next.append(state)}
        selectionID=UUID()
        selection=snapshot.mask;selectionCount=snapshot.count
        selectedCounts=[];selectionMode = .replace
        recount()
    }
    func reset() { clearSelection(); focus=nil; viewport.fit() }
    func toggleFocus(_ i:Int) {
        focus = focus==i ? nil : i
        clearProbe()
    }
    func escape() {
        if busy != nil { cancel() }
        else if readingLinks { closeLinks() }
        else if probe != nil { clearProbe() }
        else if selection != nil { clearSelection() }
        else if focus != nil { focus=nil }
        else if comparison != nil { comparison=nil }
        else if showLinks { closeLinks() }
        else { tool = .pan }
    }
    private func recount() {
        guard let selection,let grouping else { selectedCounts=[]; return }
        let stamp=selectionID
        DispatchQueue.global(qos:.userInitiated).async {
            var counts=[Int](repeating:0,count:grouping.groups.count)
            glass_tally(grouping.values.pointer,selection.pointer,selection.count,counts.count,&counts)
            let result=counts
            DispatchQueue.main.async {
                if self.selectionID==stamp && self.grouping?.id==grouping.id { self.selectedCounts=result }
            }
        }
    }
    func select(_ polygon:[SIMD2<Float>],_ rect:GlassBounds,scene:SceneData) {
        guard scene.map.id==map?.id else {return}
        applySelection { m in
            let n=scene.map.cells
            let xy=try scene.camera.positions(scene.map)
            if polygon.count>2 {
                return polygon.withUnsafeBytes { buf in
                    glass_polygon(xy.pointer,n,buf.baseAddress!.assumingMemoryBound(to:Float.self),polygon.count,rect,scene.color.values.pointer,Int32(scene.focus),m.pointer)
                }
            }
            return glass_rect(xy.pointer,n,rect,scene.color.values.pointer,Int32(scene.focus),m.pointer)
        }
    }
    func filter(_ c:Coloring,from low:Float,to high:Float,allowed:Set<Int>) {
        guard c.values.count==map?.cells else {return}
        let levels=c.groups.map {allowed.contains($0.id) ? UInt8(1):UInt8(0)}
        focus=nil
        applySelection { mask in
            glass_filter(c.values.pointer,c.values.count,low,high,levels,levels.count,mask.pointer)
        }
    }
    func invertSelection() {
        guard let selection else {return}
        applySelection(combine:false) { mask in
            glass_merge(mask.pointer,selection.pointer,mask.count,4)
        }
    }
    private func applySelection(combine:Bool=true,_ test:@escaping (Selection)throws->Int) {
        guard let count=map?.cells else {return}
        let old=selection
        let op=combine && old != nil ? selectionMode:.replace
        selectionID=UUID()
        let id=selectionID
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                let m=try Selection(count)
                let found=try test(m)
                let hits=old != nil && op != .replace ? glass_merge(m.pointer,old!.pointer,count,op.rawValue):found
                DispatchQueue.main.async {
                    guard self.selectionID==id else { return }
                    self.rememberSelection()
                    self.selection=m;self.selectionCount=hits;self.selectedCounts=[]
                    self.recount()
                    if hits==0 {self.notice("No cells match. Clear the selection or change the filter.")}
                    if self.cellPair==nil {self.clearProbe()}
                }
            } catch { DispatchQueue.main.async { self.error=error.localizedDescription } }
        }
    }
    func fitSelection() {
        guard let selection,let map,selectionCount>0 else {return}
        let id=selectionID,size=viewport.plotSize,view=viewport.camera
        DispatchQueue.global(qos:.userInitiated).async {
            guard let xy=try? view.positions(map) else {return}
            let b=glass_masked_bounds(xy.pointer,selection.pointer,selection.count)
            guard b.x0.isFinite else {return}
            let offset=SIMD2((b.x0+b.x1)/2,(b.y0+b.y1)/2)-map.center
            let zoom=min(Float(size.width)/max(0.00001,b.x1-b.x0),Float(size.height)/max(0.00001,b.y1-b.y0))*0.82/Camera().scale(map,size)
            DispatchQueue.main.async {
                if self.selectionID==id,self.map?.id==map.id {self.viewport.change(Camera(zoom:min(2000,max(0.25,zoom)),yaw:view.yaw,pitch:view.pitch,offset:offset))}
            }
        }
    }
    func scene(_ c: Coloring) -> SceneData? {
        guard let map else { return nil }
        let f=(c.id==color?.id && c.isCategorical) ? focus:nil
        return SceneData(map:map,color:c,mask:selection,focus:f ?? -1,style:style,camera:viewport.camera)
    }
    func savePlot() {
        guard let gpu,let color,let data=scene(color) else { return }
        let panel=NSSavePanel()
        panel.nameFieldStringValue="\(title) – \(color.title).png"
        panel.allowedContentTypes=[.png]
        guard panel.runModal() == .OK,let url=panel.url else { return }
        let size=viewport.plotSize
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                let png=try PlotRenderer(gpu).png(data,size:size)
                try png.write(to:url,options:.atomic)
                DispatchQueue.main.async { self.notice("Saved \(url.lastPathComponent)") }
            } catch { DispatchQueue.main.async { self.error=error.localizedDescription } }
        }
    }
}
