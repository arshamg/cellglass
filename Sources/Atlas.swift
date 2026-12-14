import Foundation
import Accelerate

typealias Values = Plane<Float>
typealias Selection = Plane<UInt8>

struct Depth {
    let axis:Int
    let values:Values
    let origin:SIMD3<Float>
    let extent:Float
}

struct Embedding: Identifiable {
    let key: String
    let axes: (Int, Int)
    let xy: Values
    let bounds: GlassBounds
    var depth:Depth?=nil
    var scatter:ScatterPair?=nil
    var cells: Int { xy.count/2 }
    var id: ObjectIdentifier { ObjectIdentifier(xy) }
    var label: String { scatter==nil ? displayMap(key)+(depth==nil ? "":" 3D"):"Scatter" }
    var width: Float { depth?.extent ?? max(0.00001,bounds.x1-bounds.x0) }
    var height: Float { depth?.extent ?? max(0.00001,bounds.y1-bounds.y0) }
    var center: SIMD2<Float> { depth==nil ? [(bounds.x0+bounds.x1)/2,(bounds.y0+bounds.y1)/2] : .zero }
}

func displayMap(_ name: String) -> String {
    let s = name.hasPrefix("X_") ? String(name.dropFirst(2)):name
    if s.lowercased()=="tsne" { return "t-SNE" }
    return s.replacingOccurrences(of:"_",with:" ").uppercased()
}
func displayField(_ name: String) -> String {
    switch name {
    case "__all__": return "All cells"
    case "n_genes": return "Genes detected"
    case "n_counts": return "Total counts"
    case "cell_states": return "Cell state"
    case "percent_mito": return "Mitochondrial fraction"
    default: return name.prefix(1).uppercased()+name.dropFirst().replacingOccurrences(of:"_",with:" ")
    }
}

struct Category: Identifiable {
    let id: Int
    let name: String
    let count: Int
    let center: SIMD2<Float>
    let z:Float
}

struct Coloring: Identifiable {
    let field: String
    let values: Values
    let groups: [Category]
    let low: Float
    let high: Float
    let gene: Int?
    var id: ObjectIdentifier { ObjectIdentifier(values) }
    var isCategorical: Bool { !groups.isEmpty }
    var title: String { gene == nil ? displayField(field) : field }
    let largest: [Category]
    func description(at i: Int) -> String {
        let x = values[i]
        guard x.isFinite else { return "Missing" }
        if isCategorical { return groups.indices.contains(Int(x)) ? groups[Int(x)].name : "Unassigned" }
        return x.formatted(.number.precision(.significantDigits(1...5)))
    }
    static func continuous(_ name: String, _ v: Values, gene: Int? = nil) -> Coloring {
        var low: Float=0, high: Float=0
        glass_range(v.pointer,v.count,&low,&high)
        return Coloring(field:name,values:v,groups:[],low:low,high:high,gene:gene,largest:[])
    }
    static func categorical(_ name: String, _ v: Values, _ labels: [String], _ map: Embedding) -> Coloring {
        var names=labels
        var counts=[Int64](repeating:0,count:names.count+1)
        var sx=[Double](repeating:0,count:names.count+1), sy=sx, sz=sx
        var valid=[Int64](repeating:0,count:names.count+1)
        glass_stats(v.pointer,map.xy.pointer,map.depth?.values.pointer,v.count,labels.count,&counts,&sx,&sy,&sz,&valid)
        if counts[names.count]>0 { names.append("Unassigned") }
        let g=names.indices.map { i -> Category in
            let n=Double(max(1,valid[i]))
            return Category(id:i,name:names[i],count:Int(counts[i]),center:[Float(sx[i]/n),Float(sy[i]/n)],z:Float(sz[i]/n))
        }
        let sorted=g.filter { $0.count>0 }.sorted { $0.count==$1.count ? $0.id<$1.id:$0.count>$1.count }
        return Coloring(field:name,values:v,groups:g,low:0,high:Float(g.count-1),gene:nil,largest:sorted)
    }
}

struct Feature: Identifiable, Hashable {
    let id: Int
    let name: String
    let accession: String
    var label: String { name.isEmpty ? accession : name }
}

struct MapSpec: Hashable {
    let key: String
    let dimensions: Int
}

struct Manifest {
    let url: URL
    let maps: [MapSpec]
    let fields: [String]
    let count: Int
    let featureCount: Int
    let matrix: String
    let index: String?
    let layerKeys: [String]
    let links: LinkedFields
    let indexPlans:[String:IndexPlan]
    var title: String { url.deletingPathExtension().lastPathComponent }
    var preferred: String { fields.first ?? "__all__" }
}
struct Loaded {
    let info: Manifest
    let map: Embedding
    let color: Coloring
}

final class StopFlag: @unchecked Sendable {
    private let lock=NSLock()
    private var stop=false
    func cancel() { lock.lock(); stop=true; lock.unlock() }
    func check() throws { lock.lock(); defer { lock.unlock() }; if stop { throw CancellationError() } }
}

// All members except returned immutable snapshots are accessed on one lane.
// The expression matrix stays on disk. Never load per-cell names on opening.
final class Reader {
    let store: Storage
    let info: Manifest
    private var cachedFeatures: [Feature]?
    var indices=[String:ColumnIndex]()
    private var pointers: [String:[Int64]] = [:]
    private var recent: [(String,Coloring)] = []
    private var cachedBytes=0
    private let workLimit=384 * 1024 * 1024
    private let maxGroups=8192
    init(url: URL) throws {
        let file=try storage(at:url)
        store=file
        let keys=try file.keys("obsm")
        let priority=["X_umap","umap","X_tsne","X_pca","spatial"]
        var options:[(String,Shape)]=[]
        for key in keys {
            let s=try file.shape("obsm/"+key)
            if s.rank==2,s.rows>0,s.columns>1,s.columns<=1_000_000,!s.text { options.append((key,s)) }
        }
        options.sort {
            func order(_ key: String)->Int {
                priority.firstIndex(of:key) ?? (key.lowercased().contains("umap") ? 5 : 6)
            }
            return (order($0.0),$0.0)<(order($1.0),$1.0)
        }
        let x=try file.shape("X")
        let obsIndex=try file.indexName("obs")
        var n=options.first?.1.rows ?? max(0,x.rows)
        if n==0,let key=obsIndex {n=try file.shape("obs/"+key).rows}
        if n==0 {n=try file.shape("raw/X").rows}
        guard n>0 else {throw GlassError("This dataset contains no cells.")}
        guard n<=120_000_000 else { throw GlassError("This map exceeds the current 120-million-point display limit.") }
        let maps=options.filter{$0.1.rows==n}.map{MapSpec(key:$0.0,dimensions:$0.1.columns)}
        let important=["cell_type","celltype","cell_types","cell_type_label","bulk_labels","annotation","cell_states","leiden","louvain","cluster","clusters","tissue","region","organ","assay","sample"]
        let fields=try file.keys("obs").filter { $0 != obsIndex && !$0.hasPrefix("__") && !$0.hasSuffix("_ontology_term_id") && $0 != "observation_joinid" }
            .sorted { (important.firstIndex(of:$0) ?? 100,$0)<(important.firstIndex(of:$1) ?? 100,$1) }
        let root=x.rows==n && x.columns>0 ? "" : "raw/"
        let matrix=root.isEmpty ? x : try file.shape("raw/X")
        let m=matrix.rows==n && matrix.columns>0 && matrix.columns<=2_000_000 ? matrix.columns:0
        var layers=[String]()
        if m>0 {
            layers.append(root+"X")
            if root.isEmpty {
                for key in try file.keys("layers") {
                    let s=try file.shape("layers/"+key)
                    if s.rows==n && s.columns==m { layers.append("layers/"+key) }
                }
            }
        }
        let links=try LinkedFields(file,root:root,cells:n,genes:m)
        var plans=[String:IndexPlan]()
        for layer in layers {
            if let plan=IndexPlan(file,source:url,matrix:layer,rows:n,cols:m) { plans[layer]=plan }
        }
        info=Manifest(url:url,maps:maps,fields:fields,count:n,featureCount:m,matrix:root+"X",index:obsIndex,layerKeys:layers,links:links,indexPlans:plans)
    }

    func initial(token:StopFlag=StopFlag()) throws -> Loaded {
        let map=try info.maps.first.map {try embedding($0.key)} ?? firstScatter(token:token)
        for field in info.fields.prefix(5) {
            if let c=try? annotation(field,map:map), c.groups.count>1 { return Loaded(info:info,map:map,color:c) }
        }
        let color=(try? annotation(info.preferred,map:map))
        if let color { return Loaded(info:info,map:map,color:color) }
        return Loaded(info:info,map:map,color:try annotation("__all__",map:map))
    }

    func embedding(_ key: String, axes: (Int,Int)=(0,1), genes:Bool=false,z:Int?=nil) throws -> Embedding {
        let specs=genes ? info.links.maps:info.maps
        let prefix=genes ? info.links.root+"varm/":"obsm/"
        let count=genes ? info.featureCount:info.count
        guard let s=specs.first(where:{$0.key==key}),axes.0>=0,axes.1>=0,axes.0 != axes.1,
              max(axes.0,axes.1)<s.dimensions else { throw GlassError("Choose two distinct axes present in this map.") }
        let xy: Values
        if axes.1==axes.0+1 {
            xy=try store.numeric(prefix+key,count,column:axes.0,width:2)
        } else {
            xy=try Values(2*count)
            for (i,col) in [axes.0,axes.1].enumerated() {
                let v=try store.numeric(prefix+key,count,column:col)
                cblas_scopy(Int32(count),v.pointer,1,xy.pointer+i,2)
            }
        }
        let b=glass_bounds(xy.pointer,count)
        guard b.x0.isFinite else { throw GlassError("This embedding has no points with finite coordinates.") }
        var map=Embedding(key:key,axes:axes,xy:xy,bounds:b)
        if let z {
            guard z>=0,z<s.dimensions,z != axes.0,z != axes.1 else {throw GlassError("Choose a distinct third axis.")}
            let values=try store.numeric(prefix+key,count,column:z)
            var lo:Float=0,hi:Float=0
            glass_range(values.pointer,count,&lo,&hi)
            let extent=max(map.width,map.height,hi-lo)
            map.depth=Depth(axis:z,values:values,origin:SIMD3(map.center,(lo+hi)/2),extent:extent)
        }
        return map
    }

    func annotation(_ field: String,map: Embedding,genes:Bool=false) throws -> Coloring {
        let n=genes ? info.featureCount:info.count
        let fields=genes ? info.links.fields:info.fields
        let prefix=genes ? info.links.root+"var/":"obs/"
        if field=="__all__" { return .categorical(field,try Values(n),["All cells"],map) }
        guard fields.contains(field) else { throw GlassError("Unknown annotation.") }
        let key=prefix+field
        let s=try store.shape(key)
        let tooMany=GlassError("This field contains more than \(maxGroups) labels. Choose an annotation with fewer groups.")
        if s.isGroup {
            if try store.shape(key+"/codes").rows==n {
                guard try store.shape(key+"/categories").rows<=maxGroups else { throw tooMany }
                let names=try store.vectorStrings(key+"/categories")
                let codes=try store.numeric(key+"/codes",n)
                return .categorical(field,codes,names,map)
            }
            let nested=try store.shape(key+"/values")
            if nested.rows==n && !nested.text {
                let v=try store.numeric(key+"/values",n)
                let mask=try store.numeric(key+"/mask",n)
                for i in 0..<n where mask[i] != 0 { v[i] = .nan }
                return .continuous(field,v)
            }
        }
        let layout = s.isGroup ? try store.shape(key+"/values") : s
        guard layout.isVector && layout.rows==n else { throw GlassError("This annotation is not a single value per cell.") }
        if layout.text {
            var lookup=[String:Int](), labels=[String]()
            let v=try Values(n)
            for lo in stride(from:0,to:n,by:32_768) {
                let values=try store.labels(key,first:lo,count:min(n-lo,32_768))
                for (i,label) in values.enumerated() {
                    if let id=lookup[label] { v[lo+i]=Float(id) }
                    else {
                        guard labels.count<maxGroups else { throw tooMany }
                        lookup[label]=labels.count; v[lo+i]=Float(labels.count); labels.append(label)
                    }
                }
            }
            return .categorical(field,v,labels,map)
        }
        let v=try store.numeric(key,n)
        if try store.shape(prefix+"__categories/"+field).isVector {
            let labels=try store.vectorStrings(prefix+"__categories/"+field)
            guard labels.count<=maxGroups else { throw tooMany }
            return .categorical(field,v,labels,map)
        }
        return .continuous(field,v)
    }

    func features() throws -> [Feature] {
        if let cachedFeatures { return cachedFeatures }
        let n=info.featureCount
        if n==0 { return [] }
        let key=info.matrix=="raw/X" ? "raw/var":"var"
        let names=try store.keys(key)
        let symbol=["feature_name","gene_symbols","gene_symbol","gene_name","symbol","gene","Gene"].first { names.contains($0) }
        var ids=[String]()
        if let index=try store.indexName(key) { ids=(try? store.labels(key+"/"+index,count:n)) ?? [] }
        var symbols=[String]()
        if let symbol { symbols=(try? store.labels(key+"/"+symbol,count:n)) ?? [] }
        let results=(0..<n).map { i -> Feature in
            let id=ids.indices.contains(i) ? ids[i] : "Column \(i+1)"
            let title=symbols.indices.contains(i) ? symbols[i] : id
            return Feature(id:i,name:title,accession:id)
        }
        cachedFeatures=results
        return results
    }

    func name(at row: Int) throws -> String {
        guard row>=0,row<info.count,let index=info.index else { return "#\(row+1)" }
        return try store.labels("obs/"+index,first:row,count:1).first ?? "#\(row+1)"
    }


    func offsets(_ path: String, length: Int, limit: Int) throws -> [Int64] {
        if let p=pointers[path] { return p }
        guard try store.shape(path+"/indptr").rows==length+1 else { throw GlassError("Invalid sparse index in \(path).") }
        let p=try store.ints(path+"/indptr",length+1)
        guard p.first==0,p.last==Int64(limit),limit>=0,limit<(1<<48) else { throw GlassError("Incomplete sparse matrix in \(path).") }
        for i in 0..<length where p[i]>p[i+1] { throw GlassError("Sparse offsets are out of order.") }
        if length<=10_000_000 { if pointers.count>2 { pointers.removeAll() }; pointers[path]=p }
        return p
    }

    func expression(_ genes: [Int], layer: String, token: StopFlag = StopFlag(),
                    progress: (Double)->Void = { _ in }) throws -> [Coloring] {
        guard info.layerKeys.contains(layer),genes.allSatisfy({ (0..<info.featureCount).contains($0) }) else {
            throw GlassError("This layer doesn’t contain the selected feature.")
        }
        if genes.isEmpty { return [] }
        let n=info.count
        guard genes.count==1 || genes.count <= workLimit / (4*n) else { throw GlassError("Choose fewer genes for this atlas.") }
        var result=[Int:Coloring]()
        for gene in genes {
            let key="\(layer):\(gene)"
            if let hit=recent.firstIndex(where:{$0.0==key}) {
                let pair=recent.remove(at:hit); recent.insert(pair,at:0)
                result[gene]=pair.1
            }
        }
        let ids=Array(Set(genes.filter{result[$0]==nil})).sorted()
        if !ids.isEmpty {
            let features=try features()
            try token.check()
            if indices[layer]==nil,let plan=info.indexPlans[layer],plan.present {indices[layer]=ColumnIndex(plan)}
            let outputs:[Values]
            if let index=indices[layer] {
                outputs=try ids.map { id in try token.check();return try index.read(id) }
            } else {
                outputs=try slices(ids,layer:layer,n:n,length:info.featureCount,rows:false,token:token,progress:progress)
            }
            try token.check()
            for (i,id) in ids.enumerated() {
                let c=Coloring.continuous(features[id].label,outputs[i],gene:id)
                result[id]=c
                cache(c,as:"\(layer):\(id)")
            }
        }
        return genes.compactMap { result[$0] }
    }

    private func cache(_ c:Coloring,as key:String) {
        recent.insert((key,c),at:0)
        cachedBytes+=c.values.bytes
        while (cachedBytes>workLimit || recent.count>48) && recent.count>1 { cachedBytes-=recent.removeLast().1.values.bytes }
    }

    func row(_ index:Int,in layer:String,token:StopFlag=StopFlag(),progress:(Double)->Void={ _ in }) throws -> Coloring {
        let key="row:\(layer):\(index)"
        if let hit=recent.firstIndex(where:{$0.0==key}) {
            let pair=recent.remove(at:hit); recent.insert(pair,at:0)
            return pair.1
        }
        let pairCell=info.links.cells.contains(layer),pairGene=info.links.genes.contains(layer)
        guard pairCell || pairGene || info.layerKeys.contains(layer) else { throw GlassError("This matrix is unavailable.") }
        let n=pairCell ? info.count:info.featureCount
        let length=pairGene ? info.featureCount:info.count
        let values=try slices([index],layer:layer,n:n,length:length,rows:true,token:token,progress:progress)[0]
        try token.check()
        let label=layer.split(separator:"/").last.map(String.init) ?? layer
        let title=label+" · "+(pairGene ? "gene ":"cell ")+String(index+1)
        let c=Coloring.continuous(title,values)
        cache(c,as:key)
        return c
    }

    // A stored CSR row is a contiguous slice, just like a CSC column.
    // The opposite direction scans once for all requested indices.
    func slices(_ ids:[Int], layer:String, n:Int, length:Int, rows:Bool, token:StopFlag,
                progress:(Double)->Void) throws -> [Values] {
        guard n>0, length>0, ids.allSatisfy({ $0>=0 && $0<length }) else { throw GlassError("Row or column is out of range.") }
        try token.check()
        let outputs=try ids.map { _ in try Values(n) }
        let shape=try store.shape(layer)
        if shape.rank==2 {
            for (i,col) in ids.enumerated() {
                try token.check()
                if rows { try store.read(layer,col,1,0,n,.float,outputs[i].pointer) }
                else { try store.read(layer,0,n,col,1,.float,outputs[i].pointer) }
                progress(Double(i+1)/Double(ids.count))
            }
        } else {
            let kind=store.attribute("encoding-type",in:layer) ?? store.attribute("h5sparse_format",in:layer) ?? ""
            let nz=try store.shape(layer+"/indices").rows
            guard try store.shape(layer+"/data").rows==nz else { throw GlassError("Sparse values and indices differ in length.") }
            let csc=kind=="csc_matrix" || kind=="csc"
            let csr=kind=="csr_matrix" || kind=="csr"
            guard csc || csr else { throw GlassError("Unsupported matrix encoding in \(layer).") }
            if rows ? csr : csc {
                let smallSlice=ids.count==1 && length>65_536 && pointers[layer]==nil
                let p=smallSlice ? [] : try offsets(layer,length:length,limit:nz)
                for (i,col) in ids.enumerated() {
                    let first:Int, limit:Int
                    if smallSlice {
                        let part=try store.ints(layer+"/indptr",2,start:col)
                        guard part[0]>=0,part[1]>=part[0],part[1]<=nz else { throw GlassError("Invalid sparse row.") }
                        first=Int(part[0]);limit=Int(part[1])
                    } else { first=Int(p[col]);limit=Int(p[col+1]) }
                    let out=outputs[i].pointer
                    // Allocate pages once before concurrent scattered writes.
                    // Only do this for columns likely to touch most pages.
                    if n>1_000_000 && limit-first>max(65_536,n/512) { memset(out,0,n*4) }
                    for pos in stride(from:first,to:limit,by:2_097_152) {
                        try token.check()
                        let count=min(2_097_152,limit-pos)
                        let rows=try Plane<Int32>(count)
                        try store.read(layer+"/indices",pos,count,0,1,.int32,rows.pointer)
                        let values=try store.numeric(layer+"/data",count,start:pos)
                        guard glass_scatter(rows.pointer,values.pointer,out,count,n) else {
                            throw GlassError("Invalid cell index in \(layer).")
                        }
                    }
                    progress(Double(i+1)/Double(ids.count))
                }
            } else {
                let p=try offsets(layer,length:n,limit:nz)
                let block=8_388_608
                let idx=try Plane<Int32>(max(1,min(block,nz)))
                let data=try Values(idx.count)
                var table=[Int32](repeating:-1,count:ids.count>1 ? length:0)
                if ids.count>1 { for (k,id) in ids.enumerated() { table[id]=Int32(k) } }
                var lo=0
                while lo<n {
                    try token.check()
                    let start=Int(p[lo])
                    var hi=lo
                    while hi<n && Int(p[hi+1])-start<=block { hi+=1 }
                    guard hi>lo else { throw GlassError("Oversized sparse row in \(layer).") }
                    let count=Int(p[hi])-start
                    if count>0 {
                        try store.read(layer+"/indices",start,count,0,1,.int32,idx.pointer)
                        try store.read(layer+"/data",start,count,0,1,.float,data.pointer)
                        p.withUnsafeBufferPointer { ptr in
                            if ids.count==1 {
                                glass_gather_column(ptr.baseAddress!+lo,hi-lo,p[lo],idx.pointer,data.pointer,Int32(ids[0]),outputs[0].pointer+lo)
                            } else {
                                var targets=outputs.map { Optional($0.pointer+lo) }
                                glass_gather_rows(ptr.baseAddress!+lo,hi-lo,p[lo],idx.pointer,data.pointer,table,table.count,&targets)
                            }
                        }
                    }
                    lo=hi; progress(Double(hi)/Double(n))
                }
            }
        }
        return outputs
    }
}
