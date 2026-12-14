import UniformTypeIdentifiers
import AppKit
import SwiftUI

struct Workspace:View {
    @ObservedObject var model: Explorer
    @State private var styleOpen=false
    @State private var filterOpen=false
    @State private var compact=false
    @State private var showSidebar=false
    var body:some View {
        VStack(spacing:0) {
            titlebar
            Hairline()
            HStack(spacing:0) {
                if model.showSources && !compact { Sidebar(model:model,downloads:model.downloads); Hairline(vertical:true) }
                VStack(spacing:0) {
                    mapControls
                    Hairline()
                    plots
                    if model.showHeat,let group=model.grouping {
                        Hairline(); Heatmap(model:model,group:group)
                    }
                    Hairline()
                    footer
                }.frame(minWidth:360,maxWidth:.infinity,maxHeight:.infinity)
                if model.showInspector { Hairline(vertical:true); Inspector(model:model) }
            }
        }
        .foregroundStyle(Ink.text)
        .tint(Ink.accent)
        .background(Color(Palette.dark)).preferredColorScheme(.dark)
        .frame(minWidth:660,minHeight:550)
        .onGeometryChange(for:Bool.self) { $0.size.width<895 } action: { small in
            compact=small
            if !small {showSidebar=false}
        }
        .onChange(of:model.showSources) {_,_ in if compact { showSidebar.toggle() } }
        .onChange(of:model.current?.url) {_,_ in showSidebar=false }
        .onChange(of:model.sheet) {_,sheet in if sheet != nil { showSidebar=false } }
        .ignoresSafeArea()
        .sheet(item:$model.sheet) { modal in
            switch modal {
            case .library: CatalogView(model:model,downloads:model.downloads)
            case .help: HelpView(model:model)
            case .scatter: ScatterDialog(model:model)
            case .about: DetailsView(model:model)
            }
        }
        .alert("Cellglass",isPresented:Binding(get:{model.error != nil},set:{if !$0 {model.error=nil}})) {
            Button("OK") { model.error=nil }
        } message: { Text(model.error ?? "") }
        .overlay {
            if model.activeDrop {
                RoundedRectangle(cornerRadius:10).fill(Ink.accent.opacity(0.1))
                    .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Ink.accent,style:StrokeStyle(lineWidth:3,dash:[7,5])))
                    .padding(8).allowsHitTesting(false)
            }
        }
        .onDrop(of:[.fileURL],isTargeted:$model.activeDrop) { providers in
            guard let p=providers.first else { return false }
            p.loadItem(forTypeIdentifier:UTType.fileURL.identifier,options:nil) { item,_ in
                if let data=item as? Data,let url=URL(dataRepresentation:data,relativeTo:nil) {
                    DispatchQueue.main.async { model.open(url) }
                }
            }
            return true
        }
    }
    var titlebar:some View {
        HStack(spacing:6) {
            HStack(spacing:5) {
                IconAction(name:"sidebar.left",tip:"Toggle library  ⌘1",on:compact ? showSidebar:model.showSources) {
                    if compact {showSidebar.toggle()} else {model.showSources.toggle()}
                }.popover(isPresented:$showSidebar) {
                    Sidebar(model:model,downloads:model.downloads).frame(height:460)
                }
                if !compact { Text("Cellglass").font(.system(size:16,weight:.semibold,design:.rounded)).tracking(-0.3) }
            }.padding(.leading,76).frame(width:compact ? 107:222,alignment:.leading)
            if model.showSources && !compact { Hairline(vertical:true).frame(height:22) }
            VStack(alignment:.leading,spacing:2) {
                Text(model.title).font(.system(size:13,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                if let a=model.current {
                    Text("\(a.count.formatted()) cells  ·  "+(model.mapPreview != nil ? "Map preview":"\(a.featureCount.formatted()) genes"+(model.isExample ? " in preview":"")))
                        .foregroundStyle(Ink.sub).font(.system(size:11)).monospacedDigit().lineLimit(1)
                }
            }.padding(.leading,10)
            Spacer(minLength:8)
            IconAction(name:"folder",tip:"Open an atlas  ⌘O") { model.openPanel() }
            IconAction(name:"square.grid.2x2",tip:"Browse datasets  ⌘B") { model.library() }
            Hairline(vertical:true).frame(height:21).padding(.horizontal,3)
            Button { model.compare() } label: {
                HStack(spacing:5) {
                    Image(systemName:"rectangle.split.2x1")
                    if !compact {Text(model.comparison == nil ? "Compare":"End comparison")}
                }.font(.system(size:12,weight:.medium)).padding(.horizontal,8).frame(height:27)
                    .background(RoundedRectangle(cornerRadius:6).fill(model.comparison==nil ? .white.opacity(0.075):Ink.accent.opacity(0.21)))
            }.buttonStyle(.plain).disabled(!model.canCompare).help("Pin the current map beside the next color view")
            Menu {
                Button("Save active plot as PNG…") { model.savePlot() }
                Button("Export selected cells as CSV…") { model.exportSelection() }.disabled(model.selection==nil)
                Divider()
                Button("Dataset details…") { model.sheet = .about }
            } label: { Image(systemName:"square.and.arrow.up").font(.system(size:13)).frame(width:28,height:27) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Export")
            IconAction(name:"sidebar.right",tip:"Toggle inspector  ⌘2",on:model.showInspector) { model.showInspector.toggle() }
        }.padding(.trailing,14).frame(height:53).background(Ink.toolbar)
    }

    var mapControls: some View {
        HStack(spacing:7) {
            if let info=model.current,let map=model.map {
                Menu {
                    ForEach(info.maps,id:\.key) { spec in
                        Button { model.chooseMap(spec) } label: {
                            if spec.key==map.key && map.depth==nil { Label(displayMap(spec.key),systemImage:"checkmark") }
                            else { Text(displayMap(spec.key)) }
                        }
                        if spec.dimensions>=3 {
                            Button { model.chooseMap(spec,z:2) } label: {
                                Label(displayMap(spec.key)+" 3D",systemImage:spec.key==map.key && map.depth != nil ? "checkmark":"cube")
                            }
                        }
                    }
                    if !info.maps.isEmpty {Divider()}
                    Button {model.sheet = .scatter} label: {
                        Label("Custom scatter…",systemImage:map.scatter==nil ? "chart.dots.scatter":"checkmark")
                    }
                } label: {
                    HStack(spacing:5) { Image(systemName:"point.3.filled.connected.trianglepath.dotted");Text(map.label).fontWeight(.medium).lineLimit(1);Image(systemName:"chevron.down").font(.system(size:9)) }
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(maxWidth:compact ? 78:148,alignment:.leading)
                if !info.links.cells.isEmpty {
                    Menu {
                        Button("Turn off cell links") {model.choosePair(nil)}
                        ForEach(info.links.cells,id:\.self) { name in
                            Button(name) { model.choosePair(name) }
                        }
                    } label: {
                        Image(systemName:"link").foregroundStyle(model.cellPair == nil ? Ink.text:Ink.accent)
                    }.menuStyle(.borderlessButton).fixedSize().help("Color by a cell relationship")
                }
                if info.featureCount>0 {
                    Button { model.toggleLinks() } label:{
                        HStack(spacing:5) {
                            Image(systemName:"arrow.left.arrow.right")
                            if !compact {Text("Genes").lineLimit(1)}
                        }.padding(.horizontal,7).frame(height:26)
                            .background(RoundedRectangle(cornerRadius:6).fill(model.showLinks ? Ink.accent.opacity(0.20):.white.opacity(0.05)))
                    }.buttonStyle(.plain).help("Link cells and genes  ⌘G")
                }
                Spacer(minLength:0)
                HStack(spacing:1) {
                    ForEach(PointerMode.allCases,id:\.self) { mode in
                        IconAction(name:mode.icon,tip:mode.rawValue,on:model.tool==mode,size:26) { model.tool=mode }
                    }
                }.padding(2).background(.white.opacity(0.045),in:RoundedRectangle(cornerRadius:7))
                Hairline(vertical:true).frame(height:19).padding(.horizontal,2)
                IconAction(name:"line.3.horizontal.decrease.circle",tip:"Filter cells and combine selections",on:model.selection != nil || filterOpen,size:26) {filterOpen.toggle()}
                    .popover(isPresented:$filterOpen,arrowEdge:.bottom) {
                        if let color=model.color {SelectionPanel(model:model,c:color).id(color.id)}
                    }
                IconAction(name:"tag",tip:"Toggle group names",on:model.style.labels,size:26) { model.style.labels.toggle() }
                IconAction(name:"slider.horizontal.3",tip:"Display settings",on:styleOpen,size:26) { styleOpen.toggle() }
                    .popover(isPresented:$styleOpen,arrowEdge:.bottom) {
                        DisplayOptions(model:model).padding(16).frame(width:260)
                    }
            } else { Spacer() }
        }.font(.system(size:12)).padding(.horizontal,13).frame(height:43).background(Ink.panel)
    }

    var plots:some View {
        ZStack {
            Color(model.style.background)
            if let color=model.color {
                HStack(spacing:0) {
                    if let left=model.comparison {
                        MapPane(model:model,viewport:model.viewport,color:left,pinned:true)
                        Hairline(vertical:true)
                    }
                    ZStack {
                        MapPane(model:model,viewport:model.viewport,color:color,pinned:false)
                        ZoomOverlay(viewport:model.viewport,model:model)
                    }.frame(maxWidth:.infinity)
                    if model.showLinks {
                        Hairline(vertical:true)
                        GenePane(model:model,viewport:model.geneViewport)
                    }
                }
            } else if model.busy==nil {
                VStack(spacing:16) {
                    Image(systemName:"point.3.filled.connected.trianglepath.dotted").font(.system(size:40)).foregroundStyle(Ink.accent)
                    Text("Open an atlas").font(.title2)
                    Text("Drop a .h5ad file or .zarr folder here.").foregroundStyle(Ink.sub)
                    HStack { Button("Open…"){model.openPanel()}; Button("Browse collections"){model.library()} }
                }
            }
            if let busy=model.busy {
                HStack(spacing:10) {
                    ProgressView().controlSize(.small)
                    Text(busy).lineLimit(1).font(.system(size:12,weight:.medium))
                    if model.progress>0 { Text(model.progress,format:.percent.precision(.fractionLength(0))).monospacedDigit().font(.caption) }
                    IconAction(name:"xmark.circle.fill",tip:"Cancel",size:21){model.cancel()}
                }.padding(.horizontal,12).padding(.vertical,7).background(.regularMaterial,in:Capsule()).padding(12)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    var footer:some View {
        HStack(spacing:7) {
            if !model.status.isEmpty {
                Text(model.status)
            } else if model.selection != nil {
                Circle().fill(Ink.aqua).frame(width:6,height:6)
                Text("\(model.selectionCount.formatted()) selected")
                Button("Clear") { model.clearSelection() }.buttonStyle(.link)
            } else if model.tool == .pan {
                if let axes=model.map?.scatter {Text(axes.x.title+" × "+axes.y.title).truncationMode(.middle)}
                else if model.map?.depth != nil { Text(compact ? "Rotate · ⌘ drag to pan":"Drag to rotate   ·   ⌘ drag to pan   ·   Scroll to zoom") }
                else {Text(compact ? "Pan, zoom or click a cell":"Drag to pan   ·   Scroll to zoom   ·   Click a cell to inspect")}
            } else {
                Text("Drag to select cells   ·   Esc to clear")
            }
            Spacer(minLength:0)
            if model.isExample { Button("Preview details"){model.sheet = .about}.buttonStyle(.link) }
            else if let item=model.mapPreview { Button("Get full file · "+item.size){model.library(item.source)}.buttonStyle(.link) }
            else if let c=model.color { Text(c.title).lineLimit(1).truncationMode(.middle) }
        }.padding(.horizontal,15).lineLimit(1).font(.system(size:11)).foregroundStyle(Ink.sub).frame(height:39).background(Ink.panel)
    }
}

struct ZoomOverlay:View {
    @ObservedObject var viewport:Viewport
    let model:Explorer
    var body:some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                HStack(spacing:2) {
                    IconAction(name:"minus",tip:"Zoom out",size:25){viewport.zoom(1/1.3)}
                    Button { viewport.fit() } label:{
                        Text(viewport.camera.zoom.formatted(.percent.precision(.fractionLength(0))))
                            .font(.system(size:11,weight:.medium,design:.monospaced)).frame(minWidth:40)
                    }.buttonStyle(.plain).help("Fit map")
                    IconAction(name:"plus",tip:"Zoom in",size:25){viewport.zoom(1.3)}
                    Hairline(vertical:true).frame(height:15)
                    IconAction(name:"arrow.up.left.and.arrow.down.right",tip:"Fit map  ⌘0",size:25){viewport.fit()}
                }.padding(3).background(.regularMaterial,in:RoundedRectangle(cornerRadius:9))
                    .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(Ink.edge))
            }
        }.padding(14)
    }
}
struct DisplayOptions:View {
    @ObservedObject var model:Explorer
    var body:some View {
        VStack(alignment:.leading,spacing:11) {
            Text("Map display").font(.headline)
            HStack { Text("Point size"); Spacer(); Text(String(format:"%.1f×",model.style.size)).monospacedDigit() }
            Slider(value:$model.style.size,in:0.4...4)
            HStack { Text("Opacity"); Spacer(); Text(model.style.alpha,format:.percent.precision(.fractionLength(0))).monospacedDigit() }
            Slider(value:$model.style.alpha,in:0.04...1)
            Toggle("Light canvas",isOn:$model.style.light)
            Toggle("Label groups",isOn:$model.style.labels)
            Toggle("Blend individual points",isOn:$model.style.individualSprites)
            Text("All cells participate. From 750,000 cells, the map shows one cell per pixel for small 2D points, favoring highlighted cells. Turn this on to blend overlaps individually.").font(.caption).foregroundStyle(.secondary)
            if let m=model.map,let spec=model.current?.maps.first(where:{$0.key==m.key}),spec.dimensions>2 {
                Hairline()
                HStack {
                    Picker("X",selection:Binding(get:{m.axes.0},set:{model.chooseMap(spec,axes:($0,m.axes.1),z:m.depth?.axis)})) {
                        ForEach(0..<min(128,spec.dimensions),id:\.self){ i in Text("\(i+1)").tag(i).disabled(i==m.axes.1 || i==m.depth?.axis) }
                    }
                    Picker("Y",selection:Binding(get:{m.axes.1},set:{model.chooseMap(spec,axes:(m.axes.0,$0),z:m.depth?.axis)})) {
                        ForEach(0..<min(128,spec.dimensions),id:\.self){ i in Text("\(i+1)").tag(i).disabled(i==m.axes.0 || i==m.depth?.axis) }
                    }
                    if let depth=m.depth {
                        Picker("Z",selection:Binding(get:{depth.axis},set:{model.chooseMap(spec,axes:m.axes,z:$0)})) {
                            ForEach(0..<min(128,spec.dimensions),id:\.self){ i in Text("\(i+1)").tag(i).disabled(i==m.axes.0 || i==m.axes.1) }
                        }
                    }
                }
            }
            Button("Restore defaults") { model.style=Style() }.buttonStyle(.link)
        }.font(.system(size:12))
    }
}
