import SwiftUI

struct GenePane: View {
    @ObservedObject var model: Explorer
    @ObservedObject var viewport:Viewport

    var body:some View {
        VStack(spacing:0) {
            controls
            Hairline()
            if let view=model.linked {
                HStack(spacing:5) {
                    Text(view.title).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength:0)
                    if let map=view.map { Text(map.label).lineLimit(1) }
                }.font(.system(size:11,weight:.medium)).foregroundStyle(Ink.sub)
                    .padding(.horizontal,12).padding(.vertical,8)
                if let map=view.map,let color=view.color,let gpu=model.gpu {
                    geneMap(map,color,gpu)
                    if view.prompt==nil { scale(color) }
                } else if let c=view.color, !model.features.isEmpty {
                    rankedRows(view,c)
                } else {
                    Spacer()
                    Image(systemName:"cursorarrow.click.2").font(.system(size:24)).foregroundStyle(Ink.accent)
                }
                if let prompt=view.prompt {
                    Text(prompt).font(.system(size:12,weight:.medium)).multilineTextAlignment(.center).foregroundStyle(Ink.sub)
                        .padding(.vertical,14).padding(.horizontal,18).fixedSize(horizontal:false,vertical:true)
                    if view.map==nil { Spacer() }
                }
            } else { Spacer() }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).background(Ink.panel)
    }

    private var controls:some View {
        HStack(spacing:5) {
            Menu {
                Button("Cell values from \(model.layer)") {
                    model.geneSource = .profile;model.readLinks()
                }
                if let info=model.current {
                    if !info.links.genes.isEmpty {
                        Section("Gene relationships") {
                            ForEach(info.links.genes,id:\.self) { key in
                                Button(key) { model.geneSource = .pair(key);model.readLinks() }
                            }
                        }
                    }
                    if !info.links.fields.isEmpty {
                        Section("Gene annotations") {
                            ForEach(info.links.fields,id:\.self) { key in
                                Button(displayField(key)) { model.geneSource = .field(key);model.readLinks() }
                            }
                        }
                    }
                }
            } label:{
                Text(model.geneSource.title).lineLimit(1).truncationMode(.middle)
            }.menuStyle(.borderlessButton).fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
            if model.readingLinks { ProgressView().controlSize(.small) }
            if let info=model.current,!info.links.maps.isEmpty {
                Menu {
                    Button("Ranked list") {model.geneMapKey="";model.readLinks()}
                    ForEach(info.links.maps,id:\.key) { spec in
                        Button(displayMap(spec.key)) {model.geneMapKey=spec.key;model.readLinks()}
                    }
                } label: {
                    Image(systemName:model.geneMapKey.isEmpty ? "list.number":"chart.dots.scatter").frame(width:20)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Choose a gene map or a ranked list")
            }
            IconAction(name:"xmark",tip:"Close gene view",size:22){model.closeLinks()}
        }.padding(.horizontal,10).frame(height:38)
    }
    private func geneMap(_ map:Embedding,_ color:Coloring,_ gpu:GPU)->some View {
        let scene=SceneData(map:map,color:color,mask:nil,focus:-1,style:model.style,camera:viewport.camera)
        return GeometryReader { geo in
            ZStack {
                PointCanvas(gpu:gpu,model:model,scene:scene,moving:viewport.moving,genes:true)
                if let i=model.geneCursor,i<map.cells,model.features.indices.contains(i) {
                    let p=viewport.camera.screen([map.xy[2*i],map.xy[2*i+1]],map,geo.size)
                    if p.x.isFinite,p.y.isFinite {
                        Circle().strokeBorder(.white,lineWidth:2).shadow(radius:2).frame(width:18,height:18)
                            .position(p).allowsHitTesting(false)
                        Text(model.features[i].label+" · "+color.description(at:i))
                            .font(.system(size:11,weight:.medium)).lineLimit(1)
                            .padding(.horizontal,9).padding(.vertical,5).background(.regularMaterial,in:Capsule())
                            .position(x:min(max(p.x,80),geo.size.width-80),y:max(14,p.y-24)).allowsHitTesting(false)
                    }
                }
            }.clipped()
        }
    }
    @ViewBuilder private func scale(_ c:Coloring)->some View {
        if c.isCategorical {
            ScrollView(.horizontal,showsIndicators:false) {
                HStack {
                    ForEach(c.largest) { g in
                        Circle().fill(Color(Palette.group(g.id,light:model.style.light))).frame(width:9,height:9)
                        Text(g.name).font(.caption).padding(.trailing,6)
                    }
                }
            }.padding(10)
        } else {
            HStack {
                Text(c.low,format:.number.precision(.significantDigits(1...4)))
                LinearGradient(colors:Palette.gradient(light:model.style.light,scheme:model.style.scheme).map{Color($0)},startPoint:.leading,endPoint:.trailing).frame(height:5).clipShape(Capsule())
                Text(c.high,format:.number.precision(.significantDigits(1...4)))
            }.font(.system(size:10,design:.monospaced)).foregroundStyle(Ink.sub).padding(10)
        }
    }
    private func rankedRows(_ view:GeneViewData,_ c:Coloring)->some View {
        ScrollView {
            LazyVStack(spacing:1) {
                ForEach(view.order,id:\.self) { i in
                    if model.features.indices.contains(i) {
                        let feature=model.features[i]
                        let amount=c.values[i]
                        Button { model.show(feature) } label:{
                            HStack(spacing:7) {
                                Text(feature.label).font(.system(size:12,weight:.medium)).lineLimit(1)
                                    .frame(maxWidth:90,alignment:.leading)
                                if c.isCategorical {
                                    Circle().fill(Color(Palette.group(Int(amount),light:model.style.light))).frame(width:8,height:8)
                                    Spacer(minLength:0)
                                } else {
                                    GeometryReader { geo in
                                        let value=amount.isFinite ? abs(amount)/max(0.00001,max(abs(c.low),abs(c.high))) : 0
                                        Capsule().fill(amount<0 ? .orange:Ink.aqua)
                                            .frame(width:geo.size.width*CGFloat(value))
                                    }.frame(height:4)
                                }
                                Text(c.description(at:i)).font(.system(size:11,design:.monospaced)).foregroundStyle(Ink.sub)
                                    .lineLimit(1).frame(minWidth:44,alignment:.trailing)
                            }.padding(7).background(RoundedRectangle(cornerRadius:5).fill(model.geneCursor==i ? Ink.accent.opacity(0.18):.clear))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Show \(feature.label) on the cell map")
                    }
                }
            }.padding(.horizontal,8)
        }.id(c.id)
    }
}
