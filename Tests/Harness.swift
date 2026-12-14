import AppKit
import SwiftUI
import MetalKit
import CryptoKit

struct Failure: Error, CustomStringConvertible {
    let description:String
    init(_ message:String) { description=message }
}

func check(_ value:@autoclosure () throws ->Bool,_ message:String) throws {
    guard try value() else { throw Failure(message) }
}
func url(_ p:String)->URL { URL(fileURLWithPath:p) }
func now()->Double { ProcessInfo.processInfo.systemUptime }

@main
struct Harness {
    @MainActor static func main() {
        setbuf(stdout,nil)
        let args=Array(CommandLine.arguments.dropFirst())
        do {
            switch args.first {
            case "ui","network": try ui(network:args.first=="network")
            case "transfer": try transfer()
            #if CAPTURE
            case "grid": try GridCheck.run()
            #endif
            case "rows": try rows()
            case "previews": try previews()
            case "search": try searchTest()
            case "index": try index(Array(args.dropFirst()))
            case "benchmark": try benchmark(Array(args.dropFirst()))
            default: try tests()
            }
        } catch { print("FAILED",error); exit(1) }
        print("PASS")
    }

    static func tests() throws {
        for format in ["h5ad","2.zarr","3.zarr"] {
            for flavor in ["csr","csc","dense"] {
                let path=".work/fixtures/"+flavor+(format=="h5ad" ? ".":"")+format
                let r=try Reader(url:url(path))
                let a=try r.initial()
                try check(a.map.cells==6 && a.map.key=="X_umap",path)
                try check(a.map.bounds.x1==5 && a.map.bounds.y1==3 && a.map.bounds.y0==0,path+" bounds")
                try check(a.color.groups.map(\.count)==[3,2,1],path+" categories")
                try check(a.color.description(at:3)=="Unassigned",path+" missing")
                try check(r.name(at:2)=="id2",path+" cell ID")
                try check(r.features().map(\.label)==["α","BB","gamma","Z"],path+" names")
                let alt=try r.embedding("X_pca",axes:(4,0))
                try check(alt.xy[0]==4 && alt.xy[1]==0 && alt.xy[9]==20,path+" PCA")
                let first=try r.expression([1],layer:"X")[0]
                try check(first.values[1]==42 && first.values[2]==0 && first.high==66,path+" single")
                let b=try r.expression([3,1,2,0],layer:"X")
                try check(b[0].values[5]==99 && b[1].id==first.id && b[2].values[3]==2 && b[3].values[0]==0,path+" multiple")
                try check(r.expression([3],layer:"layers/other")[0].values[5]==297,path+" second layer")
                let mask=try Selection(6)
                let box=GlassBounds(x0:0,y0:0,x1:2,y1:2)
                let n=glass_rect(a.map.xy.pointer,6,box,a.color.values.pointer,-1,mask.pointer)
                try check(n==3 && mask[4]==0,path+" box selection")
                let poly:[Float]=[0,0,2,0,2,2,0,2]
                let hits=glass_polygon(a.map.xy.pointer,6,poly,4,box,a.color.values.pointer,1,mask.pointer)
                try check(hits==1 && mask[1]==1,path+" lasso")
                try check(glass_pick(a.map.xy.pointer,6,1,1,2,a.color.values.pointer,-1,mask.pointer)==1,path+" inspect")
                let p=CGPoint(x:42,y:77),size=CGSize(width:500,height:400)
                var cam=Camera()
                let cursor=cam.world(p,a.map,size)
                cam.magnify(4,at:p,a.map,size)
                let restored=cam.screen(cursor,a.map,size)
                try check(hypot(p.x-restored.x,p.y-restored.y)<0.001,path+" zoom anchor")
                let output=url(".work/selected.csv")
                try CSV.selected(output,reader:r,mask:mask,map:a.map,color:first,group:a.color,token:StopFlag())
                let lines=try String(contentsOf:output,encoding:.utf8).split(separator:"\n")
                try check(lines.count==2 && lines[1].contains("2,\"id1\",1.0,1.0,\"cell_type\",\"two\",\"BB\",42.0"),"CSV selection")
                print("verified",path)
            }
        }
        for file in ["linked.h5ad","linked-v2.zarr","linked-v3.zarr"] {
            let src=url(".work/fixtures/"+file)
            if !FileManager.default.fileExists(atPath:src.path) { continue }
            let r=try Reader(url:src)
            let m=try r.embedding("X_pca",genes:true)
            try check(m.cells==256 && r.info.links.cells.count==2 && r.info.links.genes.count==3,file+" linked fields")
            try check(r.annotation("class",map:m,genes:true).groups.count==6,file+" gene categories")
            try check(r.annotation("value",map:m,genes:true).low == -100,file+" gene values")
            let links=try r.row(0,in:"obsp/links"),changed=try r.row(0,in:"obsp/other")
            let x=try r.row(0,in:"X"),y=try r.row(0,in:"layers/other")
            let v=try r.row(0,in:"varp/links"),w=try r.row(0,in:"varp/other")
            try check(links.values.count==100000 && abs(links.values[1157]-0.46235272)<0.000001,file+" obsp")
            try check(memcmp(links.values.pointer,changed.values.pointer,400000)==0,file+" obsp CSR vs CSC")
            try check(abs(x.values[0]-3.6330364)<0.000001 && y.values[0]==3*x.values[0] && x.values[1]==0,file+" X row")
            try check(abs(v.values[8]-1.6928734)<0.000001 && memcmp(v.values.pointer,w.values.pointer,1024)==0,file+" varp")
            try check(r.row(2,in:"varp/dense").values[7]==519,file+" dense varp")
            try check(r.row(0,in:"X").id==x.id,file+" cached row")
            print("verified links",file)
        }
        do {
            let r=try Reader(url:url(".work/fixtures/csr.h5ad"))
            let m=try r.embedding("X_pca",z:2)
            let cam=Camera(yaw:1.3,pitch:-0.77)
            let xy=try cam.positions(m)
            for i in 0..<m.cells {
                let pt=cam.project([m.xy[i*2],m.xy[i*2+1]],z:m.depth!.values[i],for:m)
                try check(abs(pt.x-xy[i*2])<0.00001 && abs(pt.y-xy[i*2+1])<0.00001,"rotation mismatch")
            }
        }
        let names=[Feature(id:0,name:"ABCD",accession:"f1"),Feature(id:1,name:"ab",accession:"A"),Feature(id:2,name:"AB",accession:"5"),Feature(id:3,name:"BB",accession:"aB")]
        let search=FeatureLookup(names)
        try check(search.matches("ab")==[1,2,3,0] && search.matches("F1")==[0],"duplicate symbols and exact IDs")
        for file in ["no_map.h5ad","no_map2.zarr","no_map3.zarr","numeric.h5ad","one_feature.h5ad"] {
            let r=try Reader(url:url(".work/fixtures/"+file))
            let a=try r.initial()
            guard let pair=a.map.scatter else {throw Failure("absent scatter "+file)}
            if file.hasPrefix("numeric") {
                try check(pair.x.raw[1]==42 && pair.y.raw[1]==7,"numeric axes")
            } else if file.hasPrefix("one") {
                try check(pair.x.raw[1]==2 && pair.y.raw[1]==0,"row axis")
            } else {
                try check(pair.x.raw[1]==0 && pair.y.raw[1]==42,"matrix axes")
                try check(abs(pair.y.valueAt(a.map.xy[3])-42)<0.00001,"axis scaling")
                let mask=try Selection(6);mask[1]=1
                let out=url(".work/axes.csv")
                try CSV.selected(out,reader:r,mask:mask,map:a.map,color:a.color,group:nil,token:StopFlag())
                try check(String(contentsOf:out,encoding:.utf8).contains(",0.0,42.0,"),"raw axis export")
            }
            print("verified default axes",file)
        }
        for bad in ["corrupt","empty"] {
            do {
                let r=try Reader(url:url(".work/fixtures/"+bad+".h5ad"))
                _=try r.expression([0],layer:"X")
                throw Failure("invalid \(bad) accepted")
            } catch is GlassError { print("rejected",bad) }
        }
        let entries=Library.entries
        try check(entries.count==52 && Set(entries.map(\.id)).count==52,"catalog")
        try check(Set(entries.map(\.url)).count==52 && entries.allSatisfy{$0.url.scheme=="https" && $0.cells>0 && $0.url.pathExtension=="h5ad"},"source URLs")
        for item in entries {
            guard let plan=item.preview else {throw Failure("Missing index for "+item.name)}
            try plan.validate(item)
        }
        let r=try Reader(url:Library.example)
        let a=try r.initial()
        try check(a.map.cells==486134 && r.features().count==24 && a.color.groups.count==27,"heart")
        let ref=try r.expression([0,1,2],layer:"X")
        try check(abs(ref[0].high-4.744022)<0.0001,"heart measurement")
        print("verified offline reference and catalog")
    }

    @MainActor static func spin(_ seconds:Double) {
        let t=now()+seconds
        while now()<t { RunLoop.current.run(until:Date(timeIntervalSinceNow:0.012)) }
    }
    @MainActor static func until(_ test:()->Bool,_ timeout:Double=12) throws {
        let t=now()
        while !test() && now()-t<timeout { spin(0.02) }
        try check(test(),"UI timeout")
        spin(0.15)
    }
    @MainActor static func ui(network:Bool) throws {
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let model=Explorer()
        guard model.gpu != nil else { throw Failure("no GPU") }
        let win=NSWindow(contentRect:NSRect(x:50,y:40,width:1360,height:830),
                         styleMask:[.titled,.resizable,.closable,.fullSizeContentView],backing:.buffered,defer:false)
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent=true
        win.isReleasedWhenClosed=false
        win.appearance=NSAppearance(named:.darkAqua)
        let host=NSHostingView(rootView:Workspace(model:model))
        win.contentView=host
        win.setContentSize(.init(width:1360,height:830))
        win.orderFront(nil)
        defer { win.orderOut(nil) }
        func find(_ view:NSView)->[PointView] {
            if let v=view as? PointView { return [v] }
            return view.subviews.flatMap{find($0)}
        }
        func capture(_ title:String) throws {
            spin(0.4)
            win.displayIfNeeded()
            let views=find(host)
            #if CAPTURE
            var copies=[NSImageView]()
            for view in views {
                print("draws",view.frameCount,"presented",view.presentedCount)
                guard view.frameCount>0, let image=view.captured else { throw Failure("no drawable was rendered") }
                let copy=NSImageView(frame:view.bounds)
                copy.image=image;copy.imageScaling = .scaleAxesIndependently
                view.addSubview(copy);copies.append(copy)
            }
            defer { copies.forEach{$0.removeFromSuperview()} }
            #endif
            guard let bitmap=host.bitmapImageRepForCachingDisplay(in:host.bounds) else {throw Failure("No host bitmap")}
            host.cacheDisplay(in:host.bounds,to:bitmap)
            guard let png=bitmap.representation(using:.png,properties:[:]) else { throw Failure("no PNG") }
            try png.write(to:url(".work/"+title+".png"))
            print(title,host.bounds,views.map{$0.convert($0.bounds,to:host)},bitmap.pixelsWide,bitmap.pixelsHigh)
            try check(!views.isEmpty,"Metal canvas missing")
            for v in views {
                try check(v.bounds.width>=140 && v.bounds.height>=120,"short canvas")
                try check(v.data?.map.cells==(v.genes ? model.current?.featureCount:model.map?.cells),"wrong map on screen")
            }
            if let e=model.error {throw Failure(e)}
        }
        func checkRendering() throws {
            let renderer=PlotRenderer(model.gpu!)
            let w=960,h=740
            let tex=try renderer.texture(width:w,height:h)
            let blank=try Selection(model.map!.cells)
            func pixels(_ mask:Selection?) throws ->Int {
                var style=Style();style.hideOthers=true
                let scene=SceneData(map:model.map!,color:model.color!,mask:mask,focus:-1,style:style,camera:Camera())
                let cmd=try renderer.render(scene,to:tex,scale:1,moving:false)
                cmd.waitUntilCompleted();if let error=cmd.error {throw error}
                var raw=[UInt32](repeating:0,count:w*h)
                raw.withUnsafeMutableBytes { buf in
                    tex.getBytes(buf.baseAddress!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
                }
                return raw.reduce(0){ $0+($1==raw[0] ? 0:1) }
            }
            let n=try pixels(nil),zero=try pixels(blank)
            try check(n>1000 && zero==0,"isolation failed")
            let selected=try Selection(model.map!.cells)
            for i in 0..<min(1000,selected.count) {selected[i]=1}
            let some=try pixels(selected)
            try check(some>0 && some<n,"partial mask failed")
            print("verified Metal color coverage",model.map!.cells,n,some,zero)
            let png=try renderer.png(model.scene(model.color!)!,size:CGSize(width:800,height:600))
            try check(NSBitmapImageRep(data:png)?.pixelsWide==1600,"PNG export failed")
            try png.write(to:url(".work/export-\(model.map!.cells).png"))
        }
        model.open(Library.example)
        try until({model.features.count==24})
        try capture("workspace")
        model.style.labels=true
        try capture("labels")
        model.style.labels=false
        let canvas=find(host)[0]
        let origin=canvas.convert(CGPoint(x:canvas.bounds.midX,y:canvas.bounds.midY),to:nil)
        func mouse(_ type:NSEvent.EventType,_ x:CGFloat,_ y:CGFloat,flags:NSEvent.ModifierFlags=[]) {
            let event=NSEvent.mouseEvent(with:type,location:CGPoint(x:origin.x+x,y:origin.y+y),modifierFlags:flags,timestamp:now(),windowNumber:win.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
            switch type {
            case .leftMouseDown: canvas.mouseDown(with:event)
            case .leftMouseUp: canvas.mouseUp(with:event)
            default: canvas.mouseDragged(with:event)
            }
        }
        mouse(.leftMouseDown,0,0);mouse(.leftMouseDragged,45,5);mouse(.leftMouseUp,45,5)
        try check(model.viewport.camera.offset.x != 0,"pan failed")
        model.viewport.fit()
        mouse(.leftMouseDown,-280,-280,flags:.shift);mouse(.leftMouseDragged,220,200);mouse(.leftMouseUp,220,200)
        try until({model.selectionCount>0 && !model.selectedCounts.isEmpty})
        try check(model.selectedCounts.reduce(0,+)==model.selectionCount,"incorrect counts")
        try capture("selected")
        model.clearSelection()
        try checkRendering()
        let c=model.color!,g=c.largest[0],g2=c.largest[1]
        model.filter(c,from:0,to:0,allowed:[g.id])
        try until({model.selectionCount==g.count})
        model.selectionMode = .add
        model.filter(c,from:0,to:0,allowed:[g2.id])
        try until({model.selectionCount==g.count+g2.count})
        model.selectionMode = .subtract
        model.filter(c,from:0,to:0,allowed:[g2.id])
        try until({model.selectionCount==g.count})
        model.invertSelection()
        try until({model.selectionCount==c.values.count-g.count})
        model.undoSelection()
        try check(model.selectionCount==g.count,"undo")
        model.undoSelection(redo:true)
        try check(model.selectionCount==c.values.count-g.count,"redo")
        model.undoSelection()
        model.show(model.features[3])
        try until({model.color?.gene==3})
        let values=model.color!.values
        var matching=0
        for i in 0..<values.count where c.values[i]==Float(g.id) && values[i]>=1 && values[i]<=3 {matching+=1}
        model.selectionMode = .intersect
        model.filter(model.color!,from:1,to:3,allowed:[])
        try until({model.selectionCount==matching})
        model.fitSelection()
        model.style.hideOthers=true
        try capture("filtered")
        model.style.hideOthers=false
        model.viewport.fit()
        model.clearSelection()
        model.restoreGroups()
        model.compare()
        try until({model.busy==nil})
        for i in [1,3,6,9,13] { model.pin(model.features[i]) }
        model.show(model.features[3])
        try until({model.color?.gene==3})
        model.summarize()
        try until({model.heat.count==5})
        try check(model.heat.first?.means.count==model.grouping?.groups.count,"incorrect heat")
        try capture("comparison")
        try check(model.heat[0].counts.reduce(0){$0+Int($1)}==model.map?.cells,"invalid denominator")
        model.dotPlot=true
        let groups=model.grouping!
        let top=groups.largest.first!
        model.filter(groups,from:0,to:0,allowed:[top.id])
        try until({model.selectionCount==top.count})
        model.summarize(selectedOnly:true)
        try until({model.heatSelected && model.busy==nil})
        try check(model.heat[0].counts.reduce(0){$0+Int($1)}==top.count,"invalid heatmap subset")
        try CSV.summary(url(".work/summary.csv"),rows:model.heat,layer:model.layer,group:groups,selected:true,token:StopFlag())
        try capture("dots")
        model.dotPlot=false
        model.clearSelection()
        model.showHeat=false
        model.compare()
        model.search="TTN"
        try capture("gene")
        model.search=""
        model.annotate("cell_type")
        try until({model.color?.field=="cell_type"})
        model.pinned=[]
        let pca=model.current!.maps.first{$0.key=="X_pca"}!
        model.chooseMap(pca,z:2)
        try until({model.map?.depth != nil})
        let startYaw=model.viewport.camera.yaw
        mouse(.leftMouseDown,0,0);mouse(.leftMouseDragged,65,18);mouse(.leftMouseUp,65,18)
        try check(model.viewport.camera.yaw != startYaw,"drag to orbit")
        try capture("rotation")
        try checkRendering()
        mouse(.leftMouseDown,-160,-110,flags:.shift);mouse(.leftMouseDragged,150,140);mouse(.leftMouseUp,150,140)
        try until({model.selectionCount>0})
        let n=model.selectionCount
        model.chooseMap(model.current!.maps[0])
        try until({model.map?.key=="X_umap"})
        try check(model.selectionCount==n,"selection was lost")
        model.clearSelection()
        model.inspect(25348)
        model.toggleLinks()
        try until({ model.linked?.order.count==24 })
        try capture("profile")
        model.closeLinks()
        model.clearSelection()
        win.setContentSize(.init(width:960,height:590))
        try capture("compact")
        win.setContentSize(.init(width:676,height:586))
        try capture("narrow")
        try check(host.bounds.width<710,"Narrow layout did not fit")
        win.setContentSize(.init(width:1020,height:630))
        model.library(.heart); spin(0.6)
        try check(!win.sheets.isEmpty,"collection browser missing")
        if let sheet=win.sheets.first?.contentView,let bmp=sheet.bitmapImageRepForCachingDisplay(in:sheet.bounds) {
            sheet.cacheDisplay(in:sheet.bounds,to:bmp)
            try bmp.representation(using:.png,properties:[:])?.write(to:url(".work/library.png"))
        }
        model.sheet=nil; spin(0.4)
        if network {
            let item=Library.entries.min(by:{$0.bytes<$1.bytes})!
            model.downloads.preview(item) {model.open($0)}
            try until({model.mapPreview?.id==item.id || model.downloads.error != nil || model.error != nil},100)
            if let error=model.downloads.error ?? model.error { throw Failure(error) }
            let small=model.scene(model.color!)!
            model.select([],small.map.bounds,scene:small)
            try until({model.selectionCount>0})
            let retained=model.selectionCount
            model.viewport.zoom(1.32)
            model.downloads.start(item) {model.open($0)}
            try until({model.current?.url==item.destination || model.downloads.error != nil || model.error != nil},120)
            if let error=model.downloads.error ?? model.error { throw Failure(error) }
            try check(model.current?.count==item.cells,"wrong catalog cell count")
            try check(model.selectionCount==retained && model.viewport.camera.zoom==1.32,"lost preview selection")
            print("kept preview selection",retained)
            model.reset()
            try capture("downloaded")
            try until({!model.features.isEmpty})
            if model.indexPlan != nil {
                model.panel = .genes
                if model.indexPresent {model.updateIndex(remove:true);try until({model.busy==nil})}
                model.updateIndex(remove:false)
                try until({model.indexPresent || model.error != nil},45)
                if let e=model.error {throw Failure(e)}
                model.search="ACTB"
                try capture("indexed")
                model.updateIndex(remove:true)
                try until({!model.indexPresent && model.busy==nil})
            }
            win.setContentSize(.init(width:1360,height:830))
            guard let lung=Library.entries.first(where:{$0.name=="Full atlas" && $0.source == .lung}) else {throw Failure("lung catalog")}
            model.downloads.preview(lung) { model.open($0) }
            try until({model.current?.url==lung.previewURL || model.downloads.error != nil || model.error != nil},120)
            if let error=model.downloads.error ?? model.error { throw Failure(error) }
            try check(model.mapPreview?.id==lung.id && model.map?.cells==lung.cells && model.features.isEmpty,"downloaded map mismatch")
            try capture("lung-map")
            model.panel = .genes
            try capture("lung-info")
        }
        win.setContentSize(.init(width:1360,height:830))
        model.open(Library.example)
        try until({model.busy==nil && model.features.count==24})
        let savedMap=model.map!
        model.sheet = .scatter;spin(0.6)
        guard let sheet=win.sheets.first?.contentView,let bmp=sheet.bitmapImageRepForCachingDisplay(in:sheet.bounds) else {
            throw Failure("scatter sheet missing")
        }
        sheet.cacheDisplay(in:sheet.bounds,to:bmp)
        try bmp.representation(using:.png,properties:[:])?.write(to:url(".work/axes.png"))
        model.chooseScatter(.field("n_counts"),.field("n_genes"))
        try until({model.map?.scatter != nil || model.error != nil})
        if let e=model.error {throw Failure(e)}
        try capture("scatter")
        model.chooseScatter(.coordinate(savedMap.key,0),.gene(0))
        try until({model.map?.scatter?.y.source == .gene(0)})
        try check(model.map?.scatter?.x.raw[123]==savedMap.xy[246],"mixed x axis")
        try check(abs(model.map!.scatter!.y.high-4.744022)<0.0001,"mixed y axis")
        model.chooseMap(model.current!.maps[0])
        try until({model.map?.scatter==nil && model.map?.key==savedMap.key})
        let demo=url(".work/fixtures/linked-v3.zarr")
        if FileManager.default.fileExists(atPath:demo.path) {
            win.setContentSize(.init(width:1360,height:830))
            model.open(demo)
            try until({ model.current?.url==demo && model.features.count==256 })
            model.toggleLinks()
            model.inspect(0)
            try until({model.linked?.map?.cells==256 && model.linked?.prompt==nil && !model.readingLinks})
            try check(abs((model.linked?.color?.values[0] ?? 0)-3.6330364)<0.000001,"linked profile not visible")
            model.choosePair("obsp/links")
            try until({model.busy==nil})
            try check(abs((model.color?.values[1157] ?? 0)-0.46235272)<0.000001,"obsp not visible")
            try capture("cell-links")
            model.geneSource = .pair("varp/links")
            model.show(model.features[0])
            try until({!model.readingLinks && model.busy==nil && model.color?.gene==0})
            try check(abs((model.linked?.color?.values[8] ?? 0)-1.6928734)<0.000001,"varp not visible")
            try capture("gene-links")
            model.geneSource = .field("class"); model.readLinks()
            try until({model.linked?.color?.groups.count==6})
            try capture("gene-groups")
            model.closeLinks()
        }
        let huge=url(".work/fixtures/scale10000000.h5ad")
        if FileManager.default.fileExists(atPath:huge.path) {
            win.setContentSize(.init(width:1360,height:830))
            model.open(huge)
            try until({model.map?.cells==10_000_000 && model.features.count==256})
            try capture("ten-million")
            try checkRendering()
            model.show(model.features[0])
            try until({model.color?.gene==0})
            try capture("ten-million-gene")
        }
        print("Native interaction tests complete.")
    }


    @MainActor static func transfer() throws {
        let fm=FileManager.default
        try check(Library.directory.path.hasPrefix(url(".work").path+"/"),"Use a private test home")
        let item=Library.entries.min(by:{$0.bytes<$1.bytes})!
        try check(item.bytes==23_015_570 && !fm.fileExists(atPath:item.destination.path),"Start with an empty test home")
        for entry in Library.entries {
            try check(entry.preview?.etag.hasSuffix("-\(1+(Int(entry.bytes)-1)/Multipart.bytes)\"")==true,"part count")
        }
        let loader=Downloads()
        var opened:URL?
        loader.start(item){ opened=$0 }
        loader.cancel()
        try until({loader.active==nil})
        try check(opened==nil && loader.error==nil,"pause failed")
        loader.start(item){ opened=$0 }
        try until({loader.active==nil},120)
        if let message=loader.error {throw Failure(message)}
        try check(opened==item.destination,"missing file after transfer")
        let original=try Data(contentsOf:item.destination)
        let sha=SHA256.hash(data:original).map{String(format:"%02x",$0)}.joined()
        try check(sha=="9786bfec48d2d8631540a6296d9beae194724e9637150da46adb7d900aaa6e39","reference checksum")
        print("Verified full public file",original.count,"bytes",sha)
        let saved=item.destination.appendingPathExtension("reference")
        try fm.moveItem(at:item.destination,to:saved)
        var bad=original
        bad[129]^=1
        try bad.write(to:item.partial)
        let resumed=Downloads()
        opened=nil
        resumed.start(item){opened=$0}
        try until({resumed.active==nil})
        try check(resumed.error != nil && opened==nil && !Library.hasFile(item),"modified prefix passed verification")
        print("Rejected a corrupted partial file")
        try original.prefix(Multipart.bytes+199).write(to:item.partial)
        let fresh=Downloads()
        try check(fresh.partials.contains(item.id),"partial missing after relaunch")
        fresh.start(item){opened=$0}
        try until({fresh.active==nil},120)
        if let message=fresh.error {throw Failure(message)}
        try check(opened==item.destination && !fm.fileExists(atPath:item.partial.path),"resume did not finish")
        try check(Data(contentsOf:item.destination)==original,"resume differed from full file")
        let r=try Reader(url:item.destination)
        try check(r.initial().map.cells==item.cells,"reassembled data unreadable")
        print("Verified byte-identical result after a mid-block interruption")
    }
    @MainActor static func previews() throws {
        try check(Library.directory.path.hasPrefix(url(".work").path+"/"),"Isolate preview tests in CFFIXED_USER_HOME")
        let loader=Downloads()
        var total=0
        let list=Library.entries
        let indices=CommandLine.arguments.dropFirst(2).compactMap(Int.init)
        for i in indices.isEmpty ? Array(list.indices):indices {
            let entry=list[i]
            guard let plan=entry.preview else {throw Failure("missing plan")}
            var opened:URL?
            loader.preview(entry) { opened=$0 }
            try until({opened != nil || loader.error != nil},190)
            if let error=loader.error {throw Failure(error)}
            try check(opened==entry.previewURL && entry.previewSaved,"not cached")
            let reader=try Reader(url:entry.previewURL)
            let a=try reader.initial()
            let c=try reader.annotation("cell_type",map:a.map)
            try check(a.map.cells==entry.cells && c.groups.reduce(0){$0+$1.count}==entry.cells && c.groups.count==plan.arrays["obs/cell_type/codes"]?.labels?.count,"incorrect counts")
            for field in reader.info.fields { _=try reader.annotation(field,map:a.map) }
            let sums=[a.map.xy,c.values].map{glass_checksum($0.pointer,$0.count*4)}
            if entry.source == .heart && entry.name=="All cells" { try check(sums==[4089730386,1139091282],"heart differs from source") }
            total+=plan.bytes
            print(i,entry.series,entry.name,entry.cells,plan.bytes,sums)
        }
        print("Preview bytes",total)
    }

    static func index(_ paths:[String]) throws {
        for path in paths {
            let r=try Reader(url:url(path))
            let key=r.info.matrix
            guard let plan=r.info.indexPlans[key] else {throw Failure("no indexable matrix")}
            try check(plan.destination.path.hasPrefix(url(".work").path+"/"),"Run in a private test home")
            try r.discardIndex(key)
            let n=r.info.featureCount
            let ids=Array(Set([0,1,2,n/2,n-1,n/3,n/5,n/9,3*n/4,37].filter{$0<n})).sorted()
            let source=try r.expression(ids,layer:key)
            let t=now()
            try r.buildIndex(key,token:StopFlag()) { f in
                if f==1 {print("indexed",path)}
            }
            let elapsed=now()-t
            let reader=try Reader(url:url(path))
            _=try reader.features()
            var times=[Double]()
            var checksums=[UInt32]()
            for (j,gene) in ids.enumerated() {
                let start=now()
                let result=try reader.expression([gene],layer:key)[0]
                times.append(1000*(now()-start))
                try check(reader.indices[key] != nil,"index was not used")
                try check(memcmp(result.values.pointer,source[j].values.pointer,r.info.count*4)==0,"index mismatch \(gene)")
                checksums.append(glass_checksum(result.values.pointer,r.info.count*4))
            }
            let d:[String:Any]=["file":url(path).lastPathComponent,"build_s":elapsed,"columns":ids,"checksums":checksums,"times_ms":times,"size":plan.size]
            let json=try JSONSerialization.data(withJSONObject:d,options:[.prettyPrinted,.sortedKeys])
            try json.write(to:url(".work/index-"+url(path).deletingPathExtension().lastPathComponent+".json"))
            print(path,"build",elapsed,"s",plan.size,"reads",times)
            try reader.discardIndex(key)
            try check(!plan.present,"cache wasn't cleared")
        }
    }

    static func searchTest() throws {
        let file=".work/heart.h5ad"
        let r=try Reader(url:url(file))
        let list=try r.features()
        let t=now(),index=FeatureLookup(list)
        let built=(now()-t)*1000
        print("Indexed",list.count,"names in",built,"ms")
        let queries=["A","AC","actb","TTN","gaPdh","x","ENSG00000","ensg00000000002","rop","ZZZZZZ"]
        var times=[Double]()
        for term in queries {
            let q=term.uppercased()
            let result=index.matches(q)
            let a=list.filter{$0.label.uppercased()==q || $0.accession.uppercased()==q}
            let naive=Set(list.filter{$0.label.uppercased().contains(q) || $0.accession.uppercased().contains(q)}.map(\.id))
            try check(Array(result.prefix(a.count))==a.map(\.id) && Set(result)==naive,"bad search "+term)
            for _ in 0..<30 {
                let start=now(),other=index.matches(q)
                times.append(1000*(now()-start))
                try check(result==other,"inconsistent query")
            }
        }
        print("Search median",times.sorted()[times.count/2],"p95",times.sorted()[times.count*95/100])
        let results:[String:Any]=["build_ms":built,"queries":queries,"repeats":30,"features":list.count,"times_ms":times]
        try JSONSerialization.data(withJSONObject:results,options:[.sortedKeys]).write(to:url(".work/search.json"))
    }

    static func rows() throws {
        for file in ["linked.h5ad","linked-v2.zarr","linked-v3.zarr"] {
            let path=url(".work/fixtures/"+file)
            let r=try Reader(url:path)
            var results=[String:Any]()
            for key in ["obsp","varp","X","layers/other"] {
                var times=[Double](), checksums=[UInt32]()
                let name=key.hasSuffix("p") ? key+"/links" : key
                for i in [0,7,63,39,42,93,155,201,251,14,108] {
                    let start=now()
                    let v=try r.row(i,in:name).values
                    times.append(1000*(now()-start))
                    checksums.append(glass_checksum(v.pointer,v.count*4))
                }
                let t=times.sorted()[times.count/2]
                results[key]=["checksums":checksums,"median_ms":t,"times_ms":times]
                print(file,key,t,"ms")
            }
            let out:[String:Any]=["file":file,"reader":"Cellglass","slices":results]
            let d=try JSONSerialization.data(withJSONObject:out,options:[.prettyPrinted,.sortedKeys])
            try d.write(to:url(".work/rows-glass-"+path.deletingPathExtension().lastPathComponent+".json"))
        }
    }

    static func benchmark(_ files:[String]) throws {
        let gpu=try GPU()
        let texture=try PlotRenderer(gpu).texture(width:1920,height:1440)
        print(gpu.device.name)
        for path in files {
            let name=path=="Resources/Heart.h5ad" ? "preview":url(path).deletingPathExtension().lastPathComponent
            let repetitions=name=="heart" ? 3:7
            var trials=[[String:Double]]()
            var checksums=[UInt32]()
            var count=0
            var samples=[Double](),gpuTimes=[Double](),boxTimes=[Double]()
            for k in 0..<repetitions {
                try autoreleasepool {
                    let u=url(path)
                    let start=now()
                    let r=try Reader(url:u)
                    let meta=now()
                    let a=try r.initial()
                    let loaded=now()
                    let renderer=PlotRenderer(gpu)
                    let scene=SceneData(map:a.map,color:a.color,mask:nil,focus:-1,style:Style(),camera:Camera())
                    let cmd=try renderer.render(scene,to:texture,scale:2,moving:false)
                    cmd.waitUntilCompleted(); if let e=cmd.error { throw e }
                    let frame=now()
                    // Count the feature-name fetch separately. Both column tests
                    // address the same existing column by integer index.
                    _=try r.features()
                    let names=now()
                    let g=try r.expression([0],layer:a.info.matrix)[0]
                    let column=now()
                    let second=try r.expression([0],layer:a.info.matrix)[0]
                    let again=now()
                    let gene=SceneData(map:a.map,color:second,mask:nil,focus:-1,style:Style(),camera:Camera())
                    let cm=try renderer.render(gene,to:texture,scale:2,moving:false)
                    cm.waitUntilCompleted(); if let e=cm.error { throw e }
                    let recolor=now()
                    let d=["map_ms":1000*(loaded-start),"metadata_ms":1000*(meta-start),
                           "map_draw_ms":1000*(frame-start),"names_ms":1000*(names-frame),
                           "column_ms":1000*(column-names),"repeat_ms":1000*(again-column),
                           "cached_render_ms":1000*(recolor-column)]
                    print(name,k,d)
                    trials.append(d)
                    if k==0 {
                        count=a.map.cells
                        checksums=[a.map.xy,a.color.values,g.values].map{glass_checksum($0.pointer,$0.count*4)}
                    }
                    if k==repetitions-1 {
                        for j in 0..<41 {
                            let pan=Camera(zoom:1.0+Float(j)*0.002,offset:SIMD2(Float(j)*0.003,0))
                            let next=SceneData(map:a.map,color:a.color,mask:nil,focus:-1,style:Style(),camera:pan)
                            let t=now()
                            let c=try renderer.render(next,to:texture,scale:2,moving:false)
                            c.waitUntilCompleted()
                            if let e=c.error { throw e }
                            if j>0 { samples.append(1000*(now()-t)); gpuTimes.append((c.gpuEndTime-c.gpuStartTime)*1000) }
                        }
                        for _ in 0..<10 {
                            let t=now()
                            let mask=try Selection(count)
                            _=glass_rect(a.map.xy.pointer,count,GlassBounds(x0:-6,y0:-5,x1:3,y1:4),a.color.values.pointer,-1,mask.pointer)
                            boxTimes.append(1000*(now()-t))
                        }
                    }
                }
            }
            func med(_ a:[Double])->Double { let x=a.sorted(); return (x[(x.count-1)/2]+x[x.count/2])*0.5 }
            let median=Dictionary(uniqueKeysWithValues:trials[0].keys.map{key in (key,med(trials.map{$0[key]!}))})
            var usage=rusage(); getrusage(RUSAGE_SELF,&usage)
            let values:[String:Any]=["reader":"Cellglass","file":url(path).lastPathComponent,"points":count,"checksums":checksums,
                "trials":trials,"median":median,"frame_ms":med(samples),"p95_frame_ms":samples.sorted()[37],
                "gpu":gpu.device.name,"memory_bytes":ProcessInfo.processInfo.physicalMemory,
                "cpus":ProcessInfo.processInfo.processorCount,"frame_samples_ms":samples,"gpu_samples_ms":gpuTimes,"box_samples_ms":boxTimes,
                "gpu_ms":med(gpuTimes),"box_ms":med(boxTimes),"peak_process_bytes":usage.ru_maxrss]
            let data=try JSONSerialization.data(withJSONObject:values,options:[.prettyPrinted,.sortedKeys])
            try data.write(to:url(".work/glass-\(name).json"))
            print("Done",name,median,"checksums",checksums,"frame ms",med(samples))
        }
    }
}
