import AppKit
import UniformTypeIdentifiers

enum CSV {
    // Protect text fields that a spreadsheet may parse as a formula.
    static func quote(_ s:String)->String {
        var text=s
        if let c=s.trimmingCharacters(in:.whitespacesAndNewlines).first,"=+@-".contains(c) {text="'"+s}
        return "\""+text.replacingOccurrences(of:"\"",with:"\"\"")+"\""
    }

    static func write(_ url:URL,owner:StopFlag,produce:((String)throws ->Void)throws ->Void) throws {
        let tmp=url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        let fm=FileManager.default
        guard fm.createFile(atPath:tmp.path,contents:nil,attributes:[.posixPermissions:0o600]) else {throw GlassError("Couldn’t create the export.")}
        defer {try? fm.removeItem(at:tmp)}
        let handle=try FileHandle(forWritingTo:tmp)
        defer {try? handle.close()}
        var buffer=Data()
        buffer.reserveCapacity(262144)
        try produce { line in
            buffer.append(contentsOf:line.utf8)
            if buffer.count>=262144 {
                try owner.check()
                try handle.write(contentsOf:buffer);buffer.removeAll(keepingCapacity:true)
            }
        }
        try owner.check()
        try handle.write(contentsOf:buffer)
        try handle.synchronize()
        if fm.fileExists(atPath:url.path) { _=try fm.replaceItemAt(url,withItemAt:tmp) }
        else {try fm.moveItem(at:tmp,to:url)}
    }
    static func selected(_ url:URL,reader:Reader,mask:Selection,map:Embedding,color:Coloring,
                         group:Coloring?,token:StopFlag) throws {
        guard mask.count==map.cells && reader.info.count==mask.count else {throw GlassError("Reopen this selection before exporting.")}
        try write(url,owner:token) { emit in
            let axisTitles=map.scatter.map {","+quote($0.x.title)+","+quote($0.y.title)} ?? ""
            let extra=map.scatter==nil ? (map.depth==nil ? "":",z"):",x_axis,y_axis"
            try emit("row_1_based,cell_id,x,y,grouping,group,field,value"+extra+"\n")
            let grouping=quote(group?.field ?? ""),field=quote(color.field)
            for first in stride(from:0,to:mask.count,by:32768) {
                try token.check()
                let count=min(32768,mask.count-first)
                if memchr(mask.pointer+first,1,count)==nil {continue}
                var names=[String]()
                if let key=reader.info.index {names=try reader.store.labels("obs/"+key,first:first,count:count)}
                for i in first..<(first+count) where mask.pointer[i] != 0 {
                    let id=names.isEmpty ? "\(i+1)":names[i-first]
                    let text=color.isCategorical ? quote(color.description(at:i)) : (color.values[i].isFinite ? String(color.values[i]):"")
                    let name=quote(group?.description(at:i) ?? "")
                    let z=map.depth.map { ","+String($0.values[i]) } ?? ""
                    let x=map.scatter?.x.raw[i] ?? map.xy[i*2]
                    let y=map.scatter?.y.raw[i] ?? map.xy[i*2+1]
                    try emit("\(i+1),\(quote(id)),\(x),\(y),\(grouping),\(name),\(field),\(text)\(z)\(axisTitles)\n")
                }
            }
        }
    }
    static func summary(_ url:URL,rows:[HeatRow],layer:String,group:Coloring,selected:Bool,token:StopFlag) throws {
        try write(url,owner:token) {emit in
            try emit("scope,layer,grouping,group,gene,accession,finite_measurements,mean,nonzero_fraction\n")
            let title=quote(group.field),key=quote(layer),scope=selected ? "selection":"all"
            for row in rows {
                let name=quote(row.feature.label),acc=quote(row.feature.accession)
                for g in group.largest {
                    let count=row.counts[g.id]
                    let value=count>0 ? "\(row.means[g.id]),\(row.fractions[g.id])":","
                    try emit("\(scope),\(key),\(title),\(quote(g.name)),\(name),\(acc),\(count),\(value)\n")
                }
            }
        }
    }
}

extension Explorer {
    func exportSelection() {
        guard let mask=selection,let map,let color,let current else {return}
        let group=grouping
        csv("selection") { [lane] url,token in
            guard let reader=lane.reader,reader.info.url==current.url else {throw GlassError("The open atlas changed.")}
            try CSV.selected(url,reader:reader,mask:mask,map:map,color:color,group:group,token:token)
        }
    }
    func exportSummary() {
        guard let group=grouping,!heat.isEmpty else {return}
        let rows=heat,selected=heatSelected,matrix=layer
        csv("group summary") {url,token in
            try CSV.summary(url,rows:rows,layer:matrix,group:group,selected:selected,token:token)
        }
    }
    private func csv(_ name:String,write:@escaping(URL,StopFlag)throws->Void) {
        let panel=NSSavePanel()
        panel.nameFieldStringValue="\(title) – \(name).csv"
        panel.allowedContentTypes=[.commaSeparatedText]
        guard panel.runModal() == .OK,let url=panel.url else {return}
        let token=start("Exporting "+name)
        lane.queue.async { [self] in
            do {
                try token.check()
                try write(url,token)
                DispatchQueue.main.async {self.complete(token) {self.notice("Exported "+url.lastPathComponent)}}
            } catch {fail(error,token)}
        }
    }
}
