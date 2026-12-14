import Foundation
import Metal

struct GlassError: LocalizedError, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
    var errorDescription: String? { description }
}

// Page-aligned, zero-filled VM can be mapped straight into a Metal shared buffer.
// A plane becomes immutable when handed off from the reader to the UI.
final class Plane<T>: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<T>
    let count: Int
    let bytes: Int
    private let base: UnsafeMutableRawPointer
    let offset: Int
    init(mapped: UnsafeMutableRawPointer, bytes:Int, offset:Int, count:Int) {
        self.base=mapped; self.bytes=bytes; self.offset=offset; self.count=count
        pointer=(mapped+offset).bindMemory(to:T.self,capacity:count)
    }
    init(_ count: Int) throws {
        guard count > 0, count <= (1 << 32) / MemoryLayout<T>.stride else {
            throw GlassError("This array is too large for a single display buffer.")
        }
        self.count = count
        let page = Int(getpagesize())
        bytes = ((count * MemoryLayout<T>.stride + page-1) / page) * page
        let ptr = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)
        guard let ptr, ptr != MAP_FAILED else { throw GlassError("There isn't enough memory for this view.") }
        base=ptr; offset=0
        pointer = ptr.bindMemory(to: T.self, capacity: count)
    }
    subscript(i: Int) -> T {
        get { precondition(i >= 0 && i < count); return pointer[i] }
        set { precondition(i >= 0 && i < count); pointer[i] = newValue }
    }
    func shared(on device: MTLDevice) -> MTLBuffer? {
        device.makeBuffer(bytesNoCopy: base, length: bytes, options: .storageModeShared,
                          deallocator: { [self] _,_ in withExtendedLifetime(self) {} })
    }
    deinit { munmap(base,bytes) }
}

struct Shape {
    let rows: Int, columns: Int, rank: Int, text: Bool
    init(_ rows: Int = 0, _ columns: Int = 1, _ rank: Int = 1, text: Bool = false) {
        self.rows = rows; self.columns = columns; self.rank = rank; self.text = text
    }
    var isGroup: Bool { rank == -1 }
    var isVector: Bool { rank == 1 }
}
enum NumberFormat: Int32 { case float = 1, int64 = 2, int32 = 3 }

protocol Storage: AnyObject {
    func keys(_ path: String) throws -> [String]
    func shape(_ path: String) throws -> Shape
    func attribute(_ name: String, in path: String) -> String?
    func strings(_ path: String, _ offset: Int, _ count: Int) throws -> [String]
    func read(_ path: String, _ start: Int, _ count: Int, _ column: Int, _ width: Int,
              _ format: NumberFormat, _ out: UnsafeMutableRawPointer) throws
}

func storage(at url: URL) throws -> Storage {
    if url.pathExtension.lowercased() == "zarr" || url.hasDirectoryPath {
        return try ZarrStore(url)
    }
    return try H5Store(url)
}

final class H5Store: Storage {
    private let file: Int64
    private var fast: [String: OpaquePointer] = [:]
    private var standard = Set<String>()
    init(_ url: URL) throws {
        file = glass_open(url.path)
        guard file >= 0 else { throw GlassError("Couldn’t read \(url.lastPathComponent). Choose a complete H5AD file or an AnnData Zarr folder.") }
    }
    deinit {
        for chunks in fast.values { glass_chunks_free(chunks) }
        glass_close(file)
    }
    func mappedMap(_ path:String,_ rows:Int) -> Plane<Float>? {
        var size=0, offset=0
        guard let bytes=glass_map_xy(file,path,rows,&size,&offset) else { return nil }
        return Plane<Float>(mapped:bytes,bytes:size,offset:offset,count:2*rows)
    }
    private func consume(_ text: GlassText) -> [String] {
        defer { glass_free_text(text) }
        guard let items = text.items else { return [] }
        return (0..<text.count).map { items[$0].map { String(cString: $0) } ?? "" }
    }
    func keys(_ path: String) throws -> [String] { consume(glass_keys(file,path)) }
    func attribute(_ name: String, in path: String) -> String? {
        guard let value = glass_attr(file,path,name) else { return nil }
        defer { free(value) }
        return String(cString:value)
    }
    func strings(_ path: String, _ offset: Int, _ count: Int) throws -> [String] {
        let result = consume(glass_strings(file,path,offset,count))
        guard result.count == count else { throw GlassError("Couldn’t read the text in \(path).") }
        return result
    }
    func shape(_ path: String) throws -> Shape {
        let v = glass_shape(file,path)
        return Shape(Int(v.rows),Int(v.cols),Int(v.rank),text:v.text)
    }
    func read(_ path: String, _ start: Int, _ count: Int, _ column: Int, _ width: Int,
              _ format: NumberFormat, _ out: UnsafeMutableRawPointer) throws {
        if start==0, count>=32_768, format == .float, (path.hasPrefix("obsm/") || path.hasPrefix("obs/") || path.hasPrefix("varm/")),
           glass_direct(file,path,count,column,width,out.assumingMemoryBound(to:Float.self)) { return }
        if column == 0, width == 1, count >= 64_000, !standard.contains(path) {
            if fast[path] == nil { fast[path] = glass_chunks(file,path) }
            if let c = fast[path], glass_expand(c,start,count,format.rawValue,out) { return }
            standard.insert(path)
        }
        guard glass_read(file,path,start,count,column,width,format.rawValue,out) else {
            throw GlassError("Couldn’t read \(path). Check that the dataset is complete and uses a supported compression format.")
        }
    }
}

extension Storage {
    func numeric(_ path: String, _ count: Int, start: Int = 0, column: Int = 0, width: Int = 1) throws -> Plane<Float> {
        if width==2, start==0, column==0, let file=self as? H5Store, let view=file.mappedMap(path,count) { return view }
        let v = try Plane<Float>(count * width)
        try read(path,start,count,column,width,.float,v.pointer)
        return v
    }
    func ints(_ path: String, _ count: Int, start: Int = 0) throws -> [Int64] {
        guard count >= 0 && count <= 120_000_002 else { throw GlassError("Invalid index size for \(path).") }
        if count == 0 { return [] }
        var a = [Int64](repeating:0,count:count)
        try a.withUnsafeMutableBytes { try read(path,start,count,0,1,.int64,$0.baseAddress!) }
        return a
    }
    func labels(_ path: String, first: Int = 0, count: Int? = nil) throws -> [String] {
        let s = try shape(path)
        if s.isGroup, try shape(path+"/values").isVector {
            var values=try vectorStrings(path+"/values",first:first,count:count)
            let mask=try ints(path+"/mask",values.count,start:first)
            for i in values.indices where mask[i] != 0 { values[i]="Unassigned" }
            return values
        }
        if s.isGroup, try shape(path+"/codes").isVector {
            let cats = try vectorStrings(path+"/categories")
            let n = try shape(path+"/codes").rows
            let size = count ?? n
            guard size <= 2_000_000 else { throw GlassError("Too many individual labels in \(path).") }
            let codes = try ints(path+"/codes",size,start:first)
            return codes.map { $0>=0 && $0<cats.count ? cats[Int($0)] : "Unassigned" }
        }
        return try vectorStrings(path,first:first,count:count)
    }
    func vectorStrings(_ path: String, first: Int = 0, count: Int? = nil) throws -> [String] {
        let s = try shape(path)
        let n = count ?? s.rows
        guard s.isVector, n>=0, n<=2_000_000 else { throw GlassError("Missing or oversized label list at \(path).") }
        if s.text { return try strings(path,first,n) }
        return try ints(path,n,start:first).map { String($0) }
    }
    func indexName(_ group: String) throws -> String? {
        let names = try keys(group)
        for key in [attribute("_index",in:group), "_index", "index", "name"].compactMap({$0}) where names.contains(key) {
            return key
        }
        return nil
    }
}

// Capacity-for-important-usage can be unavailable or reported as zero in
// restricted environments. Ask the actual filesystem before rejecting work.
func availableSpace(at url:URL)->Int64? {
    if let bytes=try? url.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,bytes>0 {
        return bytes
    }
    let values=try? FileManager.default.attributesOfFileSystem(forPath:url.path)
    return (values?[.systemFreeSize] as? NSNumber)?.int64Value
}
