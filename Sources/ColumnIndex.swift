import Foundation
import CryptoKit

/// Only immutable local CSR H5AD layers qualify. A Zarr directory does not
/// have a single reliable timestamp for all of its chunks.
struct IndexPlan {
    let source:URL
    let matrix:String
    let rows,cols,nonzero:Int
    let destination:URL
    private static var directory:URL {
        FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("com.arshamg.cellglass/Columns",isDirectory:true)
    }
    private static func url(for file:URL,matrix:String)->URL? {
        var s=stat()
        guard stat(file.path,&s)==0,(s.st_mode&S_IFMT)==S_IFREG else {return nil}
        let id="\(s.st_dev):\(s.st_ino):\(s.st_size):\(s.st_mtimespec.tv_sec):\(s.st_mtimespec.tv_nsec):\(s.st_ctimespec.tv_sec):\(s.st_ctimespec.tv_nsec):\(matrix)"
        let key=SHA256.hash(data:Data(id.utf8)).map { String(format:"%02x",$0) }.joined()
        return directory.appendingPathComponent(key+".cg1",isDirectory:false)
    }
    init?(_ store:Storage,source:URL,matrix:String,rows:Int,cols:Int) {
        guard store is H5Store,let kind=store.attribute("encoding-type",in:matrix),
              kind=="csr_matrix",let n=try? store.shape(matrix+"/indices").rows,n>0,n<1<<45,
              let file=Self.url(for:source,matrix:matrix) else {return nil}
        self.source=source;self.matrix=matrix
        self.rows=rows;self.cols=cols;nonzero=n
        self.destination=file
    }
    var matches:Bool {Self.url(for:source,matrix:matrix)==destination}
    var present:Bool { FileManager.default.fileExists(atPath:destination.path) }
    var maximum:Int64 {
        let bands=rows/65536+nonzero/2_097_152+2
        return Int64(6*nonzero+56*((cols+7)/8)*bands+4096)
    }
    var estimate:String {ByteCountFormatter.string(fromByteCount:maximum,countStyle:.file)}
    var size:String {
        let bytes=(try? destination.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount:Int64(bytes),countStyle:.file)
    }
}

final class ColumnIndex {
    private let handle:OpaquePointer
    private let rows:Int
    init?(_ plan:IndexPlan) {
        guard plan.matches,let h=glass_columns_open(plan.destination.path,plan.rows,plan.cols) else {return nil}
        handle=h;rows=plan.rows
    }
    deinit {glass_columns_close(handle)}
    func read(_ id:Int)throws -> Values {
        let values=try Values(rows)
        guard glass_columns_read(handle,id,values.pointer) else {
            throw GlassError("The local index could not be verified. Remove it in Dataset Details to read from the original file.")
        }
        return values
    }
}

extension Reader {
    func buildIndex(_ key:String,token:StopFlag,progress:(Double)->Void) throws {
        guard let plan=info.indexPlans[key],plan.matches else { throw GlassError("Reopen the original H5AD before building an index.") }
        if let existing=ColumnIndex(plan) {indices[key]=existing;return}
        let parent=plan.destination.deletingLastPathComponent()
        let fm=FileManager.default
        try fm.createDirectory(at:parent,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let capacity=availableSpace(at:parent)
        if let capacity,capacity<plan.maximum+1_073_741_824 {
            throw GlassError("The index needs up to \(plan.estimate) of free space plus 1 GB for the system.")
        }
        let tmp=parent.appendingPathComponent(".building-"+UUID().uuidString)
        guard let writer=glass_columns_new(tmp.path,plan.rows,plan.cols) else { throw GlassError("Couldn’t create the local index.") }
        defer { glass_columns_close(writer);try? fm.removeItem(at:tmp) }
        let p=try offsets(key,length:plan.rows,limit:plan.nonzero)
        let block=4_194_304
        let ids=try Plane<Int32>(min(plan.nonzero,block))
        let data=try Values(ids.count)
        var lo=0
        while lo<plan.rows {
            try token.check()
            let start=Int(p[lo])
            var hi=lo
            while hi<min(plan.rows,lo+65_536) && Int(p[hi+1])-start<=block {hi+=1}
            guard hi>lo else {throw GlassError("A row exceeds the index block size. The source file is unchanged.")}
            let size=Int(p[hi])-start
            if size>0 {
                try store.read(key+"/indices",start,size,0,1,.int32,ids.pointer)
                try store.read(key+"/data",start,size,0,1,.float,data.pointer)
            }
            let success=p.withUnsafeBufferPointer { ptr in
                glass_columns_append(writer,lo,hi-lo,ptr.baseAddress!+lo,ids.pointer,data.pointer)
            }
            guard success else {throw GlassError("Couldn’t index the matrix. Check the file and free disk space.")}
            lo=hi;progress(Double(lo)/Double(plan.rows))
        }
        try token.check()
        guard plan.matches,glass_columns_finish(writer) else {throw GlassError("The original file changed or the index could not be saved.")}
        try token.check()
        if plan.present { _=try fm.replaceItemAt(plan.destination,withItemAt:tmp) }
        else { try fm.moveItem(at:tmp,to:plan.destination) }
        guard let index=ColumnIndex(plan) else {throw GlassError("Couldn’t verify the finished index.")}
        indices[key]=index
    }
    func discardIndex(_ key:String) throws {
        guard let plan=info.indexPlans[key] else {return}
        indices[key]=nil
        if plan.present {try FileManager.default.removeItem(at:plan.destination)}
    }
}
