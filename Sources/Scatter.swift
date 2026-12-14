import SwiftUI
import Accelerate

enum AxisSource:Hashable {
    case row
    case field(String)
    case gene(Int)
    case coordinate(String,Int)

    var section:Int {
        switch self {
        case .gene: return 0
        case .field: return 1
        case .coordinate: return 2
        case .row: return 3
        }
    }
    func title(_ features:[Feature],layer:String)->String {
        switch self {
        case .row: return "Row number"
        case .field(let key): return displayField(key)
        case .gene(let i):
            let name=features.indices.contains(i) ? features[i].label:"Column \(i+1)"
            return name+" · "+layer.replacingOccurrences(of:"layers/",with:"")
        case .coordinate(let key,let i): return displayMap(key)+" \(i+1)"
        }
    }
}

// Preserve original Float32 values for inspection and CSV. Only the screen
// coordinates use separate linear scales, so counts and fractions can coexist.
struct PlotAxis {
    let source:AxisSource
    let title:String
    let raw:Values
    let low,high:Float
    init(_ source:AxisSource,title:String,values:Values,xy:Values,lane:Int) throws {
        self.source=source;self.title=title;self.raw=values
        var a:Float=0,b:Float=0
        glass_range(values.pointer,values.count,&a,&b)
        low=a;high=b
        let span=Double(b)-Double(a)
        var scale:Float=span>0 ? Float(2/span):0
        var shift:Float=span>0 ? Float(-(Double(a)+Double(b))/span):0
        guard scale.isFinite,shift.isFinite else {throw GlassError("This axis has an unsupported range.")}
        vDSP_vsmsa(values.pointer,1,&scale,&shift,xy.pointer+lane,2,vDSP_Length(values.count))
    }
    func valueAt(_ x:Float)->Double {
        (Double(high)+Double(low))*0.5 + Double(x)*(Double(high)-Double(low))*0.5
    }
}
struct ScatterPair {
    let x,y:PlotAxis
    let layer:String
}

extension Reader {
    func numericFields() throws -> [String] {
        try info.fields.filter { field in
            let key="obs/"+field
            var s=try store.shape(key)
            if s.isGroup {s=try store.shape(key+"/values")}
            guard s.isVector,s.rows==info.count,!s.text else {return false}
            return try !store.shape("obs/__categories/"+field).isVector
        }
    }
    func firstScatter(token:StopFlag) throws -> Embedding {
        let fields=try numericFields()
        var axes=fields.prefix(2).map(AxisSource.field)
        for i in 0..<min(2,info.featureCount) where axes.count<2 {axes.append(.gene(i))}
        if axes.count==1 {axes.insert(.row,at:0)}
        guard axes.count==2 else {
            throw GlassError("No displayable axes found. Choose a file with saved coordinates, numeric annotations or gene measurements.")
        }
        return try scatter(axes[0],axes[1],layer:info.matrix,token:token)
    }
    func scatter(_ x:AxisSource,_ y:AxisSource,layer:String,token:StopFlag) throws -> Embedding {
        guard x != y else {throw GlassError("Pick two different axes.")}
        try token.check()
        let n=info.count
        let ids=[x,y].compactMap { key -> Int? in
            if case .gene(let i)=key {return i}
            return nil
        }
        let genes=ids.isEmpty ? []:try expression(ids,layer:layer,token:token)
        let names=ids.isEmpty ? []:try features()
        let xy=try Values(n*2)
        func make(_ key:AxisSource,_ lane:Int)throws -> PlotAxis {
            try token.check()
            let v:Values
            switch key {
            case .row:
                v=try Values(n)
                var a:Float=1,b:Float=1
                vDSP_vramp(&a,&b,v.pointer,1,vDSP_Length(n))
            case .gene(let i):
                guard let data=genes.first(where:{$0.gene==i}) else {throw GlassError("This feature is unavailable.")}
                v=data.values
            case .field(let field):
                guard info.fields.contains(field) else { throw GlassError("Unknown annotation.") }
                let name="obs/"+field
                let s=try store.shape(name)
                if s.isGroup {
                    let values=try store.shape(name+"/values")
                    guard values.isVector,values.rows==n,!values.text else {throw GlassError("Choose a numeric annotation.")}
                    v=try store.numeric(name+"/values",n)
                    let mask=try store.numeric(name+"/mask",n)
                    for j in 0..<n where mask[j] != 0 {v[j] = .nan}
                } else {
                    guard s.isVector,s.rows==n,!s.text else {throw GlassError("Choose a numeric annotation.")}
                    v=try store.numeric(name,n)
                }
            case .coordinate(let map,let axis):
                guard let spec=info.maps.first(where:{$0.key==map}),axis>=0,axis<spec.dimensions else {
                    throw GlassError("This coordinate is unavailable.")
                }
                v=try store.numeric("obsm/"+map,n,column:axis)
            }
            return try PlotAxis(key,title:key.title(names,layer:layer),values:v,xy:xy,lane:lane)
        }
        let pair=try ScatterPair(x:make(x,0),y:make(y,1),layer:layer)
        guard glass_bounds(xy.pointer,n).x0.isFinite else {throw GlassError("There are no finite pairs on these axes.")}
        return Embedding(key:"",axes:(0,1),xy:xy,bounds:GlassBounds(x0:-1,y0:-1,x1:1,y1:1),scatter:pair)
    }
}

extension Explorer {
    func chooseScatter(_ x:AxisSource,_ y:AxisSource) {
        sheet=nil
        let source=layer
        setLayout("Reading scatter axes") {reader,token in
            try reader.scatter(x,y,layer:source,token:token)
        }
    }
}

struct ScatterDialog:View {
    @ObservedObject var model:Explorer
    @State private var fields=[String]()
    @State private var horizontal:AxisSource
    @State private var vertical:AxisSource
    init(model:Explorer) {
        self.model=model
        let prior=model.map?.scatter
        let selected=model.color?.gene ?? model.pinned.first?.id ?? 0
        let other=model.pinned.first(where:{$0.id != selected})?.id ?? (selected==0 ? 1:0)
        func axis(_ i:Int,_ gene:Int)->AxisSource {
            if model.features.indices.contains(gene) {return .gene(gene)}
            if let key=model.current?.maps.first?.key { return .coordinate(key,i) }
            return .row
        }
        _horizontal=State(initialValue:prior?.x.source ?? axis(0,selected))
        _vertical=State(initialValue:prior?.y.source ?? axis(1,other))
    }
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Text("Plot two values per cell").font(.title2.bold())
                Spacer()
                Button {swap(&horizontal,&vertical)} label:{Image(systemName:"arrow.left.arrow.right")}
                    .help("Swap axes")
            }
            Text("Each axis uses its own linear scale. Select points to inspect or export the original values.").font(.callout).foregroundStyle(.secondary)
            HStack(spacing:18) {
                AxisPicker(name:"X axis",model:model,fields:fields,selection:$horizontal)
                Divider()
                AxisPicker(name:"Y axis",model:model,fields:fields,selection:$vertical)
            }.frame(height:272)
            Divider()
            HStack {
                if horizontal==vertical {Text("Choose different axes.").foregroundStyle(.orange)}
                else if horizontal.section==0 || vertical.section==0 {Text("Values from "+model.layer).foregroundStyle(.secondary)}
                Spacer()
                Button("Cancel") {model.sheet=nil}.keyboardShortcut(.cancelAction)
                Button("Plot") {model.chooseScatter(horizontal,vertical)}
                    .keyboardShortcut(.defaultAction).disabled(horizontal==vertical)
            }
        }.padding(23).frame(width:634).background(Ink.panel).preferredColorScheme(.dark)
        .onAppear {
            model.lane.queue.async { [self] in
                guard let r=model.lane.reader,let list=try? r.numericFields() else {return}
                DispatchQueue.main.async {fields=list}
            }
        }
    }
}
private struct AxisPicker: View {
    let name:String
    @ObservedObject var model:Explorer
    let fields:[String]
    @Binding var selection:AxisSource
    @State private var query=""
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            Text(name).fontWeight(.semibold)
            Menu {
                if !model.features.isEmpty {
                    Button("Gene") {selection = .gene(model.color?.gene ?? model.pinned.first?.id ?? 0)}
                }
                if !fields.isEmpty {
                    Menu("Annotation") {
                        ForEach(fields,id:\.self){field in Button(displayField(field)){selection = .field(field)}}
                    }
                }
                ForEach(model.current?.maps ?? [],id:\.key) {map in
                    Menu(displayMap(map.key)) {
                        ForEach(0..<min(map.dimensions,128),id:\.self) {i in
                            Button("Axis \(i+1)") {selection = .coordinate(map.key,i)}
                        }
                    }
                }
                Button("Row number") {selection = .row}
            } label: { Text(["Gene","Annotation","Map coordinate","Row number"][selection.section]) }
            Text(selection.title(model.features,layer:model.layer)).lineLimit(1).fontWeight(.medium).foregroundStyle(Ink.accent)
            if case .gene(let index)=selection {
                TextField("Find a gene or ID",text:$query).textFieldStyle(.roundedBorder)
                let ids=model.axisMatches(query)
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:1) {
                        if ids.isEmpty {Text("No matching genes").foregroundStyle(.secondary).padding(6)}
                        ForEach(ids,id:\.self) {i in
                            let feature=model.features[i]
                            Button {selection = .gene(i)} label:{
                                HStack(spacing:6) {
                                    Text(feature.label).fontWeight(.medium).lineLimit(1)
                                    Spacer(minLength:4)
                                    Text(feature.accession).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
                                }.padding(.horizontal,7).frame(height:24)
                                    .background(i==index ? Ink.accent.opacity(0.19):.clear,in:RoundedRectangle(cornerRadius:5))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.id(query)
            } else {
                Text("Use the menu above to change this axis.").foregroundStyle(.secondary).font(.callout)
                Spacer()
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}


struct ScatterLabels:View {
    let scene:SceneData
    let axes:ScatterPair
    var body:some View {
        Canvas {ctx,size in
            guard size.width>150 && size.height>170 else {return}
            let map=scene.map,camera=scene.camera
            let ink=scene.style.light ? Color.black:Color.white
            let font=Font.system(size:10,weight:.medium,design:.monospaced)
            let caption=Font.system(size:11,weight:.semibold)
            func badge(_ value:String,at point:CGPoint,anchor:UnitPoint,header:Bool=false) {
                let text=Text(value).font(header ? caption:font).foregroundStyle(ink.opacity(header ? 0.9:0.77))
                let resolved=ctx.resolve(text),bounds=resolved.measure(in:CGSize(width:min(225,size.width-50),height:16))
                let rect=CGRect(x:point.x-bounds.width*anchor.x,y:point.y-bounds.height*anchor.y,width:bounds.width,height:bounds.height)
                ctx.fill(Path(roundedRect:rect.insetBy(dx:-4,dy:-2),cornerRadius:4),with:.color(Color(scene.style.background).opacity(0.82)))
                ctx.draw(resolved,in:rect)
            }
            let step=camera.scale(map,size)
            let ticks=step>160 ? 5:3
            for i in 0..<ticks {
                let f=Float(i)*2/Float(ticks-1)-1
                let pt=camera.screen([f,f],map,size)
                if pt.x>38 && pt.x<size.width-26 && (axes.x.low != axes.x.high || f==0) {
                    let s=axes.x.valueAt(f).formatted(.number.precision(.significantDigits(1...4)))
                    badge(s,at:CGPoint(x:pt.x,y:size.height-53),anchor:.center)
                }
                if pt.y>38 && pt.y<size.height-43 && (axes.y.low != axes.y.high || f==0) {
                    let s=axes.y.valueAt(f).formatted(.number.precision(.significantDigits(1...4)))
                    badge(s,at:CGPoint(x:10,y:pt.y),anchor:.leading)
                }
            }
            let x=size.width<500 ? 12:size.width/2
            badge("X   "+axes.x.title,at:CGPoint(x:x,y:size.height-12),anchor:size.width<500 ? .leading:.center,header:true)
            badge("Y   "+axes.y.title,at:CGPoint(x:12,y:size.width<500 ? 41:15),anchor:.leading,header:true)
        }
    }
}
