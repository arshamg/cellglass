import SwiftUI

struct Inspector:View {
    @ObservedObject var model: Explorer
    @State private var groupSearch=""
    @FocusState private var searching:Bool
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            VStack(alignment:.leading,spacing:11) {
                HStack {
                    MicroTitle("Color by")
                    Spacer()
                    if let info=model.current,info.layerKeys.count>1 {
                        Menu {
                            ForEach(info.layerKeys,id:\.self){ layer in
                                Button { model.setLayer(layer) } label: {
                                    if layer==model.layer { Label(layer,systemImage:"checkmark") } else { Text(layer) }
                                }
                            }
                        } label: { Text(model.layer).lineLimit(1).font(.caption) }.fixedSize()
                    }
                }
                Picker("Color by",selection:Binding(get:{model.panel},set:{mode in
                    if mode == .fields && model.color?.gene != nil && model.grouping != nil { model.restoreGroups() }
                    else { model.panel=mode }
                })) {
                    Text("Annotations").tag(InspectorMode.fields)
                    Text("Genes").tag(InspectorMode.genes)
                }.pickerStyle(.segmented).labelsHidden().disabled(model.current==nil)
                if model.panel == .fields {
                    if let current=model.current {
                        let chosen=model.color?.gene==nil ? model.color?.field : model.grouping?.field
                        Picker("Field",selection:Binding(get:{chosen ?? "__all__"},set:{model.annotate($0)})) {
                            Text("All cells").tag("__all__")
                            ForEach(current.fields,id:\.self){ Text(displayField($0)).tag($0) }
                        }.labelsHidden().frame(maxWidth:.infinity)
                    }
                } else {
                    HStack(spacing:6) {
                        Image(systemName:"magnifyingglass").foregroundStyle(Ink.sub)
                        TextField("Gene name or ID",text:$model.search).textFieldStyle(.plain).focused($searching)
                            .onSubmit { if let i=model.results.first {model.show(model.features[i])} }
                        if !model.search.isEmpty { Button { model.search="" } label:{ Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain) }
                    }.padding(7).background(.white.opacity(0.07),in:RoundedRectangle(cornerRadius:6))
                }
            }.padding(15)
            Hairline()
            if let color=model.color,!color.isCategorical {
                ScaleView(model:model,color:color)
                Hairline()
            }
            if model.panel == .fields {
                if let group=model.grouping {
                    if model.color?.id != group.id {
                        Button("Show \(group.title.lowercased())") { model.restoreGroups() }.buttonStyle(.link).padding(12)
                    }
                    groups(group)
                } else { Spacer() }
            } else { genes }
            if !model.pinned.isEmpty { pinTray }
            if model.selection != nil {
                Hairline()
                HStack {
                    Text("\(model.selectionCount.formatted()) selected").monospacedDigit()
                    Spacer()
                    Button("Export") { model.exportSelection() }.buttonStyle(.link)
                    IconAction(name:"xmark",tip:"Clear selection",size:20){model.clearSelection()}
                }.font(.system(size:12)).padding(13)
            }
        }.frame(width:264).background(Ink.panel)
        .onReceive(NotificationCenter.default.publisher(for:.init("FocusGene"))) { note in
            if (note.object as? Explorer) === model { searching=true }
        }
        .onAppear { if model.panel == .genes { searching=true } }
        .onChange(of:model.panel) { _,mode in
            if mode == .genes { searching=true }
        }
        .onChange(of:model.grouping?.id) {_,_ in groupSearch=""}
    }
    private func groups(_ group:Coloring) -> some View {
        let filtered=group.largest.filter{groupSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(groupSearch)}
        return VStack(spacing:0) {
            HStack {
                Text("\(group.largest.count) groups")
                Spacer()
                if model.focus != nil { Button("Show all") { model.focus=nil }.buttonStyle(.link) }
                else { Text(model.selectedCounts.isEmpty ? "Cells":"Selected") }
            }.font(.system(size:11,weight:.medium)).foregroundStyle(Ink.sub).padding(.horizontal,16).padding(.top,13).padding(.bottom,8)
            if group.groups.count>40 { TextField("Filter groups",text:$groupSearch).padding(.horizontal,14).padding(.bottom,8) }
            ScrollView {
                LazyVStack(spacing:1) {
                    ForEach(filtered) { g in
                        let has=model.selectedCounts.indices.contains(g.id)
                        let count=has ? model.selectedCounts[g.id]:g.count
                        LegendRow(group:g,count:count,total:has ? model.selectionCount:group.values.count,
                                  focused:model.focus==g.id,muted:model.focus != nil && model.focus != g.id,
                                  light:model.style.light) {
                            if model.color?.id != group.id { model.restoreGroups() }
                            model.toggleFocus(g.id)
                        }
                    }
                }.padding(.horizontal,8).padding(.bottom,9)
            }
        }
    }
    @ViewBuilder private var genes: some View {
        let found=model.results
        if let item=model.mapPreview {
            VStack(alignment:.leading,spacing:11) {
                Text("Map preview").font(.headline)
                Text("This preview includes all cell positions and selected annotations. Gene values are available in the full file.")
                    .font(.system(size:12)).foregroundStyle(Ink.sub).fixedSize(horizontal:false,vertical:true)
                Button("Get full file · "+item.size) { model.library(item.source) }
            }.padding(15)
            Spacer()
        } else if model.features.isEmpty {
            Text(model.current?.featureCount==0 ? "This file contains coordinates without an expression matrix. Choose Annotations to color the map.":"Loading gene names…")
                .font(.system(size:12)).foregroundStyle(Ink.sub).padding(16)
            Spacer()
        } else {
            HStack {
                Text("\(found.count.formatted()) genes").monospacedDigit()
                Spacer()
                Text("Pin to compare").help("Pin up to 12 genes to see a grouped heatmap.")
            }.font(.system(size:11)).foregroundStyle(Ink.sub).padding(.horizontal,15).padding(.vertical,10)
            if model.indexPlan != nil {
                Button { model.confirmIndex() } label: {
                    Label(model.indexPresent ? "Local index ready":"Index genes for faster access…",systemImage:model.indexPresent ? "checkmark.circle":"bolt")
                        .font(.caption)
                }.buttonStyle(.link).padding(.horizontal,15).padding(.bottom,8).disabled(model.busy != nil)
                    .help(model.indexPresent ? "Manage the local gene index":"Make a local index for fast column reads")
            }
            if model.isExample {
                Button { model.library(.heart) } label: {
                    Label("Explore the full atlas",systemImage:"arrow.down.circle").font(.caption)
                }.buttonStyle(.link).padding(.horizontal,15).padding(.bottom,8)
            }
            if found.isEmpty {
                Text("No matching genes in this layer.").foregroundStyle(Ink.sub).font(.caption).padding(15)
                Spacer()
            } else {
                FeatureTable(model:model).padding(.horizontal,8)
            }
        }
    }

    private var pinTray:some View {
        VStack(alignment:.leading,spacing:9) {
            Hairline()
            HStack {
                Text("\(model.pinned.count) pinned").font(.caption).foregroundStyle(Ink.sub)
                Spacer()
                Button("Clear") { model.pinned=[];model.showHeat=false;model.heat=[] }.buttonStyle(.link).font(.caption)
            }
            ScrollView(.horizontal,showsIndicators:false) {
                HStack {
                    ForEach(model.pinned) { f in
                        Button { model.pin(f) } label: { HStack(spacing:4) { Text(f.label); Image(systemName:"xmark").font(.system(size:8)) }
                            .font(.caption).padding(.vertical,4).padding(.horizontal,6).background(.white.opacity(0.09),in:Capsule()) }
                            .buttonStyle(.plain).help("Unpin \(f.label)")
                    }
                }
            }
            Button { model.summarize() } label: { Label("Compare by \(model.grouping?.title.lowercased() ?? "group")",systemImage:"square.grid.3x3.fill").frame(maxWidth:.infinity) }
                .disabled(model.grouping==nil || model.busy != nil)
        }.padding(.horizontal,13).padding(.bottom,12)
    }
}

struct LegendRow: View {
    let group:Category, count:Int, total:Int
    let focused:Bool,muted:Bool,light:Bool
    let action:()->Void
    @State private var hover=false
    var body:some View {
        let tint=Color(Palette.group(group.id,light:light))
        let fraction=Double(count)/Double(max(1,total))
        Button(action:action) {
            VStack(spacing:5) {
                HStack(spacing:8) {
                    Circle().fill(tint).frame(width:9,height:9)
                    Text(group.name).lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true).font(.system(size:12,weight:focused ? .semibold:.regular))
                    Spacer(minLength:1)
                    Text(count.formatted()).fixedSize().font(.system(size:11,design:.monospaced)).foregroundStyle(Ink.sub)
                }
                GeometryReader { geo in
                    Capsule().fill(.white.opacity(0.055)).overlay(alignment:.leading) {
                        Capsule().fill(tint.opacity(0.78)).frame(width:count==0 ? 0 : max(1,geo.size.width*fraction))
                    }
                }.frame(height:2).padding(.leading,17)
            }.padding(.horizontal,8).padding(.vertical,7)
                .background(RoundedRectangle(cornerRadius:6).fill(focused ? tint.opacity(0.16):.white.opacity(hover ? 0.06:0)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).opacity(muted && !hover ? 0.55:1)
            .help("\(group.name) · \(count.formatted()) cells (\(fraction.formatted(.percent.precision(.fractionLength(2)))))\nClick to focus or restore.")
            .onHover{hover=$0}
    }
}

struct ScaleView: View {
    @ObservedObject var model:Explorer
    let color:Coloring
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(color.title).lineLimit(1).font(.system(size:13,weight:.semibold))
                Spacer()
                Menu {
                    Button("Sunset"){ model.style.scheme=0 }
                    Button("Tide"){ model.style.scheme=1 }
                    Divider()
                    Toggle("Log color scale",isOn:$model.style.logarithmic)
                } label: { Text(model.style.logarithmic ? "Log":"Linear") }.fixedSize().controlSize(.small)
                if model.grouping != nil { IconAction(name:"xmark",tip:"Restore annotations",size:19){model.restoreGroups()} }
            }
            LinearGradient(colors:Palette.gradient(light:model.style.light,scheme:model.style.scheme).map{Color($0)},startPoint:.leading,endPoint:.trailing)
                .frame(height:8).clipShape(Capsule())
            HStack {
                Text(color.low,format:.number.precision(.significantDigits(1...4)))
                Spacer()
                Text(color.high,format:.number.precision(.significantDigits(1...4)))
            }.font(.system(size:10,design:.monospaced)).foregroundStyle(Ink.sub)
        }.padding(.horizontal,15).padding(.vertical,10)
    }
}
