import Foundation
import CryptoKit

extension Entry {
    var partial:URL {destination.appendingPathExtension("partial")}
    var retained:Int64 {
        guard let meta=try? partial.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
              meta.isRegularFile==true,let n=meta.fileSize else {return 0}
        return Int64(n)
    }
}

// These versioned S3 objects have 8 MiB upload parts. Use the publisher's
// multipart ETag as a transfer checksum. HTTPS authenticates the source.
struct Multipart {
    static let bytes=8<<20
    var digests=Data()
    var count:Int { digests.count/16 }
    mutating func append(_ block:Data) {
        digests.append(contentsOf:Insecure.MD5.hash(data:block))
    }
    var tag:String {
        let hash=Insecure.MD5.hash(data:digests).map{String(format:"%02x",$0)}.joined()
        return "\""+hash+"-\(count)\""
    }
}

/// Fetch four bounded byte ranges concurrently. The serial delegate publishes
/// only a contiguous prefix. A stopped process can lose at most one partial
/// block on disk and a handful of requests in flight. The source is immutable.
final class AtlasTransfer:NSObject,URLSessionDataDelegate,@unchecked Sendable {
    private let entry:Entry,plan:PreviewPlan
    private let queue=OperationQueue()
    private var session:URLSession!
    private var file:FileHandle?
    private let token=StopFlag()
    private var stopped=false
    private var next=0
    private var parts=Multipart()
    private var buffer=[Int:Data]()
    private var indices=[Int:Int]()
    private var complete=Set<Int>()
    private var retries=[Int:Int]()
    private let update:(Double)->Void
    private let done:(String?,Bool)->Void
    private let stride=Multipart.bytes
    private var blocks:Int {1+(Int(entry.bytes)-1)/stride}
    private var lastUpdate:TimeInterval=0
    private static let changed=GlassError("The publisher returned a different version or an incomplete range. Check the collection source and try again.")
    private static let damaged=GlassError("The partial file did not match the published atlas. Discard it from the download menu before retrying.")
    private static let magic=Data([137,72,68,70,13,10,26,10])

    init(_ item:Entry,_ plan:PreviewPlan,update:@escaping(Double)->Void,done:@escaping(String?,Bool)->Void) {
        entry=item;self.plan=plan;self.update=update;self.done=done
        super.init()
        queue.maxConcurrentOperationCount=1
        queue.qualityOfService = .utility
        let config=URLSessionConfiguration.ephemeral
        config.urlCache=nil;config.httpShouldSetCookies=false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource=600
        config.httpMaximumConnectionsPerHost=4
        session=URLSession(configuration:config,delegate:self,delegateQueue:queue)
    }
    func start() {
        queue.addOperation { [self] in
            do {
                try plan.validate(entry)
                guard plan.etag.hasSuffix("-\(blocks)\"") else {throw Self.changed}
                let fd=Darwin.open(entry.partial.path,O_RDWR|O_CREAT|O_EXLOCK|O_NONBLOCK|O_NOFOLLOW,0o600)
                guard fd>=0 else {throw GlassError("Couldn’t open the download. Check the library folder and try again.")}
                let h=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
                file=h
                var meta=stat()
                guard fstat(fd,&meta)==0,meta.st_mode&S_IFMT==S_IFREG,meta.st_uid==getuid(),
                      meta.st_nlink==1,meta.st_size<=entry.bytes else {throw Self.damaged}
                // Resume only at full block boundaries, even after a sudden quit.
                let bytes=Int(meta.st_size)
                let valid=meta.st_size==entry.bytes ? blocks:bytes/stride
                for i in 0..<valid {
                    try token.check()
                    guard let old=try h.read(upToCount:length(i)),old.count==length(i),
                          i != 0 || old.starts(with:Self.magic) else {throw Self.damaged}
                    parts.append(old)
                    report()
                }
                if valid==blocks {try publish();return}
                let offset=UInt64(valid*stride)
                if bytes>offset {try h.truncate(atOffset:offset)}
                try h.seek(toOffset:offset)
                next=valid
                schedule()
            } catch {finish(error)}
        }
    }
    func pause() {
        token.cancel()
        queue.addOperation { [self] in finish(CancellationError()) }
    }
    private func length(_ i:Int)->Int {min(stride,Int(entry.bytes)-i*stride)}
    private func range(_ i:Int)->String {"\(i*stride)-\(i*stride+length(i)-1)"}
    private func request(_ i:Int) {
        var req=URLRequest(url:entry.url)
        req.setValue("bytes="+range(i),forHTTPHeaderField:"Range")
        req.setValue(plan.etag,forHTTPHeaderField:"If-Match")
        req.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        let task=session.dataTask(with:req)
        buffer[i]=Data(capacity:length(i))
        indices[task.taskIdentifier]=i
        task.resume()
    }
    private func schedule() {
        while indices.count<4 && next<blocks && next<parts.count+6 {
            request(next); next+=1
        }
    }
    private func report() {
        let now=ProcessInfo.processInfo.systemUptime
        if now-lastUpdate<0.12 {return}
        lastUpdate=now
        let received=parts.count*stride+buffer.values.reduce(0){$0+$1.count}
        let f=min(1,Double(received)/Double(entry.bytes))
        DispatchQueue.main.async { [update] in update(f) }
    }
    private func publish() throws {
        guard let file,parts.tag==plan.etag,try file.offset()==UInt64(entry.bytes) else {throw Self.damaged}
        try token.check()
        try file.synchronize()
        let fm=FileManager.default
        guard !fm.fileExists(atPath:entry.destination.path) else {
            throw GlassError("A file with this name already exists. Check the library folder in Finder.")
        }
        try fm.moveItem(at:entry.partial,to:entry.destination)
        finish(nil)
    }
    private func finish(_ failure:Error?) {
        guard !stopped else {return}
        stopped=true
        session.invalidateAndCancel()
        try? file?.close();file=nil
        buffer.removeAll()
        let paused=failure is CancellationError
        let message=paused ? nil:failure?.localizedDescription
        DispatchQueue.main.async { [done] in done(message,paused) }
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,
                    completionHandler:@escaping(URLSession.ResponseDisposition)->Void) {
        guard !stopped,let i=indices[dataTask.taskIdentifier],let http=response as? HTTPURLResponse else {
            completionHandler(.cancel);return
        }
        guard http.statusCode==206,http.url?.scheme=="https",
              http.value(forHTTPHeaderField:"Content-Range")=="bytes \(range(i))/\(entry.bytes)",
              http.value(forHTTPHeaderField:"ETag")==plan.etag else {
            completionHandler(.cancel);finish(Self.changed);return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
        guard !stopped,let i=indices[dataTask.taskIdentifier] else {return}
        guard buffer[i]!.count+data.count<=length(i) else {finish(Self.changed);return}
        buffer[i]!.append(data)
        report()
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        guard !stopped,let i=indices.removeValue(forKey:task.taskIdentifier) else {return}
        do {
            try token.check()
            if let error {
                if retries[i,default:0]<2 {
                    retries[i,default:0]+=1;request(i);return
                }
                throw error
            }
            guard let file,buffer[i]?.count==length(i) else {throw Self.changed}
            complete.insert(i)
            while complete.remove(parts.count) != nil {
                try token.check()
                guard let data=buffer.removeValue(forKey:parts.count),
                      parts.count>0 || data.starts(with:Self.magic) else {throw Self.changed}
                try file.write(contentsOf:data)
                parts.append(data)
            }
            if parts.count==blocks {try publish()} else {schedule()}
        } catch {finish(error)}
    }
}
