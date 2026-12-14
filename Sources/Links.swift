import Foundation

/// Valid saved relationships only. Pair matrices must address the same axis
/// as the points they color. Nothing is inferred from gene or cell names.
struct LinkedFields {
    let cells, genes, fields: [String]
    let maps: [MapSpec]
    let root:String

    init(_ store:Storage,root:String,cells:Int,genes:Int) throws {
        self.root=root
        func pairs(_ path:String,_ n:Int) throws -> [String] {
            guard n>0 else { return [] }
            return try store.keys(path).compactMap { name in
                let key=path+"/"+name
                let s=try store.shape(key)
                return s.rows==n && s.columns==n && !s.text && (s.rank==2 || s.isGroup) ? key:nil
            }.sorted()
        }
        self.cells=try pairs("obsp",cells)
        self.genes=try pairs(root+"varp",genes)
        let group=root+"var"
        let index=try store.indexName(group)
        self.fields=try store.keys(group).filter { $0 != index && !$0.hasPrefix("__") && $0 != "feature_name" }.sorted()
        self.maps=try store.keys(root+"varm").compactMap { key in
            let s=try store.shape(root+"varm/"+key)
            guard genes>0,s.rows==genes,s.columns>1,s.columns<=1_000_000,s.rank==2,!s.text else { return nil }
            return MapSpec(key:key,dimensions:s.columns)
        }.sorted{$0.key<$1.key}
    }
}

enum GeneSource: Hashable {
    case profile
    case field(String)
    case pair(String)
    var title:String {
        switch self {
        case .profile: return "Selected cell"
        case .field(let key): return displayField(key)
        case .pair(let key): return key
        }
    }
}

struct GeneViewData {
    let map:Embedding?
    let color:Coloring?
    let order:[Int]
    let title:String
    let prompt:String?
}

extension Reader {
    func geneView(mapKey:String,cached:Embedding?,source:GeneSource,cell:Int?,gene:Int?,layer:String,
                  token:StopFlag) throws -> GeneViewData {
        try token.check()
        let map:Embedding?
        if mapKey.isEmpty { map=nil }
        else if cached?.key==mapKey { map=cached }
        else { map=try embedding(mapKey,genes:true) }
        var prompt:String?
        var values:Coloring?
        var title=source.title
        switch source {
        case .profile:
            if let cell {
                values=try row(cell,in:layer,token:token)
                title="Cell \((cell+1).formatted()) · \(layer)"
            } else { prompt="Click a cell to see its values across genes." }
        case .pair(let matrix):
            if let gene {
                values=try row(gene,in:matrix,token:token)
                title=try features()[gene].label+" · "+matrix
            } else { prompt="Click a gene or choose one in the inspector." }
        case .field(let key):
            // Only the group counts are needed in list mode.
            let coordinates:Embedding
            if let map { coordinates=map }
            else {
                coordinates=Embedding(key:"",axes:(0,1),xy:try Values(info.featureCount*2),bounds:GlassBounds())
            }
            values=try annotation(key,map:coordinates,genes:true)
        }
        try token.check()
        var order=[Int]()
        if let c=values,map==nil {
            let raw=c.values.pointer
            order=Array(0..<c.values.count)
            order.sort {
                let a=raw[$0], b=raw[$1]
                if !a.isFinite || !b.isFinite { return a.isFinite || (!b.isFinite && $0<$1) }
                return a==b ? $0<$1 : (c.isCategorical ? a<b:a>b)
            }
        }
        if values==nil,let map { values=try annotation("__all__",map:map,genes:true) }
        try token.check()
        return GeneViewData(map:map,color:values,order:order,title:title,prompt:prompt)
    }
}

extension Explorer {
    func clearProbe() {
        probe=nil
        if cellPair != nil { cellPair=nil; if let grouping { color=grouping } }
        if showLinks,case .profile=geneSource { readLinks() }
    }
    func resetLinks() {
        closeLinks(); cellPair=nil; geneCursor=nil; geneSource = .profile; geneMapKey=""
    }
    func closeLinks() {
        linkToken?.cancel(); linkToken=nil; readingLinks=false
        showLinks=false; linked=nil; geneViewport.fit()
    }
    func toggleLinks() {
        if showLinks { closeLinks(); return }
        guard let info=current,info.featureCount>0 else { return }
        comparison=nil
        showLinks=true
        geneMapKey=info.links.maps.first?.key ?? ""
        if let gene=color?.gene { geneCursor=gene }
        readLinks()
    }
    func readLinks() {
        guard showLinks else { return }
        linkToken?.cancel()
        let token=StopFlag()
        linkToken=token;readingLinks=true
        let cached=linked?.map, key=geneMapKey, source=geneSource
        let cell=probe?.index, gene=geneCursor, matrix=layer
        lane.queue.async { [self] in
            do {
                guard let reader=lane.reader else { throw GlassError("Open an atlas first.") }
                let next=try reader.geneView(mapKey:key,cached:cached,source:source,cell:cell,gene:gene,layer:matrix,token:token)
                DispatchQueue.main.async {
                    guard self.linkToken===token else { return }
                    self.linkToken=nil;self.readingLinks=false
                    if next.map?.id != cached?.id { self.geneViewport.fit() }
                    self.linked=next
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.linkToken===token else { return }
                    self.linkToken=nil;self.readingLinks=false;self.linked=nil
                    self.error=error.localizedDescription
                }
            }
        }
    }
    func choosePair(_ key:String?) {
        if key==nil { restoreGroups(); return }
        guard let key,current?.links.cells.contains(key)==true else { return }
        cellPair=key
        if let index=probe?.index { showPair(key,index:index) }
        else { notice("Click a cell to color the map by its row of \(key).") }
    }
    func showPair(_ key:String,index:Int) {
        let token=start("Reading \(key)")
        lane.queue.async { [self] in
            do {
                guard let reader=lane.reader else { throw GlassError("Open an atlas first.") }
                let c=try reader.row(index,in:key,token:token)
                DispatchQueue.main.async {
                    self.complete(token) {
                        guard self.cellPair==key,self.probe?.index==index else { return }
                        self.color=c; self.focus=nil;self.panel = .fields
                    }
                }
            } catch { fail(error,token) }
        }
    }
}
