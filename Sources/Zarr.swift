import Foundation

// Local AnnData Zarr. Only the intersecting chunks are read. v3 shards are
// memory-mapped, so selecting one column doesn't allocate an entire shard.
private typealias JSON = [String:Any]
private let malformed = GlassError("A Zarr chunk or its metadata is invalid. Check that the entire folder was copied.")
private let unsupported = GlassError("Unsupported Zarr encoding. Use AnnData with little-endian data and Blosc, zstd, gzip or no compression.")
private let chunkLimit = 256 * 1024 * 1024

private struct Node {
    var attrs: JSON = [:]
    var shape = Shape(0,0,0)
    var dtype = ""
    var chunk = [1,1]
    var shard = [1,1]
    var sharded = false
    var indexFirst = false
    var indexCRC = false
    var sep = "."
    var prefix = ""
    var codec = ""
    var crc = false
    var kind = ""
    var elementBytes = 0
    var fill: Double = 0
    var badCodec = false
    var nativeKind: Int32 {
        switch dtype.first {
        case "i": return Int32(elementBytes)
        case "u","b": return Int32(10+elementBytes)
        case "f": return Int32(20+elementBytes)
        default: return 0
        }
    }
    var count: Int { chunk[0]*chunk[1] }
    init(attrs: JSON, metadata: JSON?, v3: Bool, isGroup: Bool) throws {
        self.attrs = attrs
        guard let m=metadata, let dims=m["shape"] as? [Int], (1...2).contains(dims.count) else {
            if isGroup {
                let d = attrs["shape"] as? [Int] ?? []
                shape = Shape(d.first ?? 0,d.count==2 ? d[1] : 0,-1)
            }
            return
        }
        guard dims.allSatisfy({$0 >= 0 && $0 < 1<<48}) else { throw malformed }
        var blocks: [Int]?
        var codecs: [JSON] = []
        let named = ["float32":"f4","float64":"f8","float16":"f2","int8":"i1","int16":"i2","int32":"i4","int64":"i8","uint8":"u1","uint16":"u2","uint32":"u4","uint64":"u8","bool":"b1","string":"O"]
        if v3 {
            let grid = (m["chunk_grid"] as? JSON)?["configuration"] as? JSON
            blocks = grid?["chunk_shape"] as? [Int]
            let key = m["chunk_key_encoding"] as? JSON
            let config = key?["configuration"] as? JSON
            sep = config?["separator"] as? String ?? "/"
            if key?["name"] as? String != "v2" { prefix = "c"+sep }
            dtype = named[m["data_type"] as? String ?? ""] ?? ""
            codecs = m["codecs"] as? [JSON] ?? []
            if codecs.first?["name"] as? String == "sharding_indexed" {
                guard let spec=codecs.first?["configuration"] as? JSON,
                      let outer=blocks, let inner=spec["chunk_shape"] as? [Int],
                      let innerCodecs=spec["codecs"] as? [JSON], let idx=spec["index_codecs"] as? [JSON],
                      outer.count==dims.count, outer.allSatisfy({ $0>0 && $0<=Int(Int32.max) }) else { throw malformed }
                sharded = true; shard=outer.count==1 ? [outer[0],1] : outer
                blocks=inner; codecs=innerCodecs
                indexFirst = spec["index_location"] as? String == "start"
                indexCRC = idx.last?["name"] as? String == "crc32c"
                if idx.first?["name"] as? String != "bytes" || idx.count != (indexCRC ? 2:1)
                    || (idx.first?["configuration"] as? JSON)?["endian"] as? String == "big" { badCodec=true }
            }
        } else {
            let raw = m["dtype"] as? String ?? ""
            dtype=raw.trimmingCharacters(in:CharacterSet(charactersIn:"<|="))
            if raw.hasPrefix(">") || m["order"] as? String == "F" && dims.count==2 { badCodec=true }
            blocks=m["chunks"] as? [Int]
            sep=m["dimension_separator"] as? String ?? "."
            codecs = m["filters"] as? [JSON] ?? []
            if let comp=m["compressor"] as? JSON { codecs.append(comp) }
        }
        guard sep=="/" || sep==".", let b=blocks,b.count==dims.count,
              b.allSatisfy({$0>0 && $0<=chunkLimit}) else { throw malformed }
        chunk = dims.count==1 ? [b[0],1]:b
        if !sharded { shard=chunk }
        guard shard[0]%chunk[0]==0,shard[1]%chunk[1]==0,
              (shard[0]/chunk[0])*(shard[1]/chunk[1]) <= 8_000_000 else { throw malformed }
        for c in codecs {
            let name = (c["name"] ?? c["id"]) as? String ?? ""
            switch name {
            case "bytes":
                if (c["configuration"] as? JSON)?["endian"] as? String == "big" { badCodec=true }
            case "vlen-utf8","vlen-bytes": kind="vlen"
            case "crc32c": crc=true
            case "zstd","blosc","gzip","zlib": codec=name
            default: badCodec=true
            }
        }
        if dtype=="O" { kind="vlen"; elementBytes=4 }
        else if dtype.first=="S" || dtype.first=="U" {
            kind=String(dtype.prefix(1))
            guard let chars=Int(dtype.dropFirst()),(1...65536).contains(chars) else { throw malformed }
            elementBytes=chars*(kind=="S" ? 1:4)
        } else if let bytes=Int(dtype.dropFirst()),[1,2,4,8].contains(bytes) {
            elementBytes=bytes
        } else { badCodec=true }
        if let f=m["fill_value"] as? NSNumber { fill=f.doubleValue }
        if m["fill_value"] as? String == "NaN" { fill = .nan }
        shape=Shape(dims[0],dims.count==2 ? dims[1]:1,dims.count,text:!kind.isEmpty)
    }
}

final class ZarrStore: Storage {
    private let root: URL
    private var nodes: [String:Node] = [:]
    private var lastShard: (URL,Data)?
    private let shardLock=NSLock()
    // Called by workers only for immutable shard files. Metadata remains
    // confined to the file queue. Output row ranges never overlap.
    private func loadBytes(_ url: URL, sharded: Bool) throws -> Data? {
        if sharded {
            shardLock.lock()
            defer { shardLock.unlock() }
            if let cached=lastShard, cached.0==url { return cached.1 }
            guard let d=try loadBytes(url,sharded:false) else { return nil }
            lastShard=(url,d)
            return d
        }
        do { return try Data(contentsOf:url,options:.alwaysMapped) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { return nil }
    }
    init(_ url: URL) throws {
        root = url.resolvingSymlinksInPath().standardizedFileURL
        guard try shape("").isGroup else { throw GlassError("Select the root of an AnnData Zarr store.") }
    }
    private func location(_ path: String) throws -> URL {
        if path.isEmpty { return root }
        guard !path.split(separator:"/").contains("..") else { throw malformed }
        let u=root.appendingPathComponent(path,isDirectory:false).standardizedFileURL.resolvingSymlinksInPath()
        guard u.path.hasPrefix(root.path+"/") else { throw malformed }
        return u
    }
    func keys(_ path: String) throws -> [String] {
        let u = try location(path)
        return (try? FileManager.default.contentsOfDirectory(atPath:u.path).filter{ !$0.hasPrefix(".") && $0 != "zarr.json" }.sorted()) ?? []
    }
    private func json(_ path: String) throws -> JSON? {
        let u=try location(path)
        if !FileManager.default.fileExists(atPath:u.path) { return nil }
        let d=try Data(contentsOf:u,options:.mappedIfSafe)
        guard d.count<=64<<20,let obj=try JSONSerialization.jsonObject(with:d) as? JSON else { throw malformed }
        return obj
    }
    private func node(_ path: String) throws -> Node {
        if let a=nodes[path] { return a }
        let base=path.isEmpty ? "" : path+"/"
        let a: Node
        if let meta=try json(base+"zarr.json") {
            a=try Node(attrs:meta["attributes"] as? JSON ?? [:],metadata:meta,v3:true,isGroup:meta["node_type"] as? String=="group")
        } else {
            a=try Node(attrs:json(base+".zattrs") ?? [:],metadata:json(base+".zarray"),v3:false,isGroup:json(base+".zgroup") != nil)
        }
        nodes[path]=a
        return a
    }
    func shape(_ path: String) throws -> Shape { try node(path).shape }
    func attribute(_ name: String, in path: String) -> String? { (try? node(path))?.attrs[name] as? String }

    private func verify(_ d: Data) throws -> Data {
        guard d.count>=4 else { throw malformed }
        let ok=d.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset:d.count-4,as:UInt32.self)==glass_crc32c(raw.baseAddress,d.count-4)
        }
        guard ok else { throw GlassError("Zarr checksum failed. The dataset may be incomplete.") }
        return d.dropLast(4)
    }
    private func tile(_ path: String, _ a: Node, _ r: Int, _ c: Int) throws -> Data? {
        guard !a.badCodec,a.count<=chunkLimit/max(1,a.elementBytes) else { throw unsupported }
        let y=r*a.chunk[0], x=c*a.chunk[1]
        var key=a.prefix+String(y/a.shard[0])
        if a.shape.rank==2 { key+=a.sep+String(x/a.shard[1]) }
        let url=try location(path+"/"+key)
        guard var d=try loadBytes(url,sharded:a.sharded) else { return nil }
        guard !d.isEmpty else { throw malformed }
        if a.sharded {
            let nr=a.shard[0]/a.chunk[0],nc=a.shard[1]/a.chunk[1]
            let indexSize=nr*nc*16+(a.indexCRC ? 4:0)
            guard indexSize<=d.count else { throw malformed }
            let index=a.indexFirst ? d.prefix(indexSize) : d.suffix(indexSize)
            if a.indexCRC { _=try verify(index) }
            let pos=((r%nr)*nc+(c%nc))*16
            let (off,len)=index.withUnsafeBytes { ($0.loadUnaligned(fromByteOffset:pos,as:UInt64.self),$0.loadUnaligned(fromByteOffset:pos+8,as:UInt64.self)) }
            if off==UInt64.max && len==UInt64.max { return nil }
            guard off<=d.count,len<=d.count-Int(off) else { throw malformed }
            d=d[Int(off)..<Int(off+len)]
        }
        if a.crc { d=try verify(d) }
        if a.codec.isEmpty { return d }
        return try d.withUnsafeBytes { raw in
            let expected=glass_unpacked_size(a.codec,raw.baseAddress,raw.count)
            var cap=expected>0 ? expected : (a.kind=="vlen" ? min(chunkLimit,max(a.count*48,raw.count*5)) : a.count*a.elementBytes)
            while cap>0 && cap<=chunkLimit {
                var unpacked=Data(count:cap), n=0
                let ok=unpacked.withUnsafeMutableBytes { glass_decompress(a.codec,raw.baseAddress,raw.count,$0.baseAddress,cap,&n) }
                if ok { return unpacked.prefix(n) }
                if a.kind != "vlen" || expected>0 || cap==chunkLimit { break }
                cap=min(chunkLimit,cap*2)
            }
            throw GlassError("Couldn’t decode the \(a.codec) chunk in \(path).")
        }
    }

    func strings(_ path: String, _ offset: Int, _ count: Int) throws -> [String] {
        if count==0 { return [] }
        let a=try node(path)
        guard a.shape.text,offset>=0,count>0,offset+count<=a.shape.rows else { throw malformed }
        var result=[String]()
        let h=a.chunk[0]
        for r in offset/h...(offset+count-1)/h {
            let lo=max(0,offset-r*h), hi=min(h,offset+count-r*h)
            guard let d=try tile(path,a,r,0) else { result += repeatElement("",count:hi-lo); continue }
            try d.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
                if a.kind=="vlen" {
                    guard raw.count>=4,raw.loadUnaligned(as:UInt32.self)>=hi else { throw malformed }
                    var pos=4
                    for i in 0..<hi {
                        guard pos+4<=raw.count else { throw malformed }
                        let size=Int(raw.loadUnaligned(fromByteOffset:pos,as:UInt32.self)); pos+=4
                        guard pos+size<=raw.count else { throw malformed }
                        if i>=lo { result.append(String(decoding:raw[pos..<pos+size],as:UTF8.self)) }
                        pos+=size
                    }
                } else {
                    let w=a.elementBytes
                    guard hi*w<=raw.count else { throw malformed }
                    for i in lo..<hi {
                        let range=raw[i*w..<(i+1)*w]
                        if a.kind=="S" { result.append(String(decoding:range.prefix{$0 != 0},as:UTF8.self)) }
                        else { result.append((String(bytes:range,encoding:.utf32LittleEndian) ?? "").trimmingCharacters(in:CharacterSet(charactersIn:"\0"))) }
                    }
                }
            }
        }
        return result
    }

    func read(_ path: String, _ start: Int, _ count: Int, _ column: Int, _ width: Int,
              _ format: NumberFormat, _ out: UnsafeMutableRawPointer) throws {
        if count==0 { return }
        let a=try node(path)
        guard !a.shape.text,a.shape.rank>0,start>=0,count>0,column>=0,width>0,start+count<=a.shape.rows,
              column+width<=a.shape.columns else { throw malformed }
        let h=a.chunk[0],w=a.chunk[1],bytes=a.elementBytes
        let first=start/h, last=(start+count-1)/h
        guard !a.badCodec,bytes>0,a.count<=chunkLimit/bytes else { throw unsupported }
        let outputWidth=format == .int64 ? 8:4
        let kind=a.nativeKind
        func readRow(_ r:Int) throws {
            for c in column/w...(column+width-1)/w {
                let data=try self.tile(path,a,r,c) ?? Data()
                let lo=max(column,c*w),end=min(column+width,c*w+w)
                try data.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
                    guard raw.isEmpty || raw.count>=a.count*bytes else { throw malformed }
                    let from=max(start,r*h), to=min(start+count,r*h+h)
                    let srcBase=(from-r*h)*w+lo-c*w
                    let dstBase=(from-start)*width+lo-column
                    if !raw.isEmpty, let input=raw.baseAddress {
                        if end-lo==w && width==w {
                            if glass_unpack_column(input+srcBase*bytes,(to-from)*w,1,kind,out+dstBase*outputWidth,1,format.rawValue) { return }
                        } else if end-lo<=4 {
                            var copied=true
                            for j in 0..<(end-lo) {
                                if !glass_unpack_column(input+(srcBase+j)*bytes,to-from,w,kind,out+(dstBase+j)*outputWidth,width,format.rawValue) { copied=false;break }
                            }
                            if copied { return }
                        }
                    }
                    for row in from..<to {
                        let dst=(row-start)*width+lo-column
                        let src=((row-r*h)*w+lo-c*w)*bytes
                        if !raw.isEmpty && ((a.dtype=="f4" && format == .float) || (a.dtype=="i4" && format == .int32) || (a.dtype=="i8" && format == .int64)) {
                            memcpy(out+dst*bytes,raw.baseAddress!+src,(end-lo)*bytes)
                            continue
                        }
                        for i in 0..<(end-lo) {
                            let j=src+i*bytes
                            let val: Double
                            if raw.isEmpty { val=a.fill }
                            else {
                                switch a.dtype {
                                case "f2": val=Double(raw.loadUnaligned(fromByteOffset:j,as:Float16.self))
                                case "f4": val=Double(raw.loadUnaligned(fromByteOffset:j,as:Float.self))
                                case "f8": val=raw.loadUnaligned(fromByteOffset:j,as:Double.self)
                                case "i1": val=Double(Int8(bitPattern:raw[j]))
                                case "b1","u1": val=Double(raw[j])
                                case "i2": val=Double(raw.loadUnaligned(fromByteOffset:j,as:Int16.self))
                                case "u2": val=Double(raw.loadUnaligned(fromByteOffset:j,as:UInt16.self))
                                case "i4": val=Double(raw.loadUnaligned(fromByteOffset:j,as:Int32.self))
                                case "u4": val=Double(raw.loadUnaligned(fromByteOffset:j,as:UInt32.self))
                                case "i8": val=Double(raw.loadUnaligned(fromByteOffset:j,as:Int64.self))
                                case "u8": val=Double(raw.loadUnaligned(fromByteOffset:j,as:UInt64.self))
                                default: throw unsupported
                                }
                            }
                            switch format {
                            case .float: out.storeBytes(of:Float(val),toByteOffset:(dst+i)*4,as:Float.self)
                            case .int64:
                                guard let x=Int64(exactly:val) else { throw malformed }
                                out.storeBytes(of:x,toByteOffset:(dst+i)*8,as:Int64.self)
                            case .int32:
                                guard let x=Int32(exactly:val) else { throw malformed }
                                out.storeBytes(of:x,toByteOffset:(dst+i)*4,as:Int32.self)
                            }
                        }
                    }
                }
            }
        }
        let workers=min(8,last-first+1,max(1,(64<<20)/(a.count*bytes)))
        if workers<=1 || count*width<32_768 {
            for r in first...last { try readRow(r) }
        } else {
            let failure=ChunkFailure()
            DispatchQueue.concurrentPerform(iterations:workers) { k in
                do {
                    for r in stride(from:first+k,through:last,by:workers) { try readRow(r) }
                } catch { failure.record(error) }
            }
            if let error=failure.error { throw error }
        }
    }
}

private final class ChunkFailure: @unchecked Sendable {
    private let lock=NSLock()
    private(set) var error:Error?
    func record(_ e:Error) { lock.lock();error=e;lock.unlock() }
}
