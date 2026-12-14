import Foundation

/// Offsets in versioned, immutable publisher assets. The arrays described
/// here have independent HDF5 deflate chunks, compatible with Zarr v2 zlib.
struct PreviewPlan: Decodable {
    struct ArraySpec: Decodable {
        let dtype:String
        let shape,block:[Int]
        let zlib:Bool
        let tiles:[[Int]]
        let labels:[String]?
    }
    let id:String
    let url:URL
    let etag:String
    let bytes:Int
    let ranges:[[Int]]  // half-open byte intervals
    let arrays:[String:ArraySpec]
    static let plans:[String:PreviewPlan] = {
        guard let data=try? Data(contentsOf:Library.resource("Previews","json")),
              let list=try? JSONDecoder().decode([PreviewPlan].self,from:data) else { return [:] }
        return Dictionary(list.map{($0.id,$0)},uniquingKeysWith:{a,_ in a})
    }()
    static let changed=GlassError("The published file has changed or the server declined a range request. Use the full download or check the dataset source.")
    var size:String { ByteCountFormatter.string(fromByteCount:Int64(bytes),countStyle:.file) }
    func validate(_ item:Entry) throws {
        guard item.id==id, item.url==url, url.scheme=="https", url.host=="datasets.cellxgene.cziscience.com",
              !ranges.isEmpty, ranges.count<=256, bytes<=80<<20, !etag.isEmpty,
              arrays["obsm/X_umap"]?.shape == [item.cells,2],
              arrays["obs/cell_type/codes"]?.shape == [item.cells] else { throw Self.changed }
        var end=0, sum=0
        for r in ranges {
            guard r.count==2,r[0]>=end,r[1]<=item.bytes,r[1]>r[0],r[1]-r[0]<=8<<20 else { throw Self.changed }
            sum+=r[1]-r[0];end=r[1]
        }
        guard sum==bytes else { throw Self.changed }
        for (name,a) in arrays {
            guard ["obsm/X_umap","obs/cell_type/codes","obs/assay/codes","obs/tissue/codes"].contains(name),
                  a.shape.first==item.cells,a.shape.count==a.block.count,(1...2).contains(a.shape.count),
                  a.block.allSatisfy({$0>0 && $0<=8_388_608}),!a.tiles.isEmpty,
                  ["<f4","<f8","|i1","<i2","<i4","<i8"].contains(a.dtype) else {throw Self.changed}
            for t in a.tiles {
                guard t.count==2+a.shape.count,t.allSatisfy({$0>=0}),t[0]<=item.bytes,t[1]>0,t[1]<=8<<20,
                      ranges.contains(where:{ $0[0]<=t[0] && t[0]+t[1]<=$0[1] }) else { throw Self.changed }
            }
        }
    }
}

extension Entry {
    var preview:PreviewPlan? { PreviewPlan.plans[id] }
    var previewURL:URL {
        Library.directory.appendingPathComponent(url.deletingPathExtension().lastPathComponent+".zarr",isDirectory:true)
    }
    var previewSaved:Bool {
        FileManager.default.fileExists(atPath:previewURL.appendingPathComponent(".cellglass-ready").path)
    }
}

extension PreviewPlan {
    /// Verify all zlib checksums and lengths before publishing the cache.
    /// Join small chunks into a single array for cheap subsequent mmap reads.
    func install(_ parts:[Int:Data],for entry:Entry) throws {
        let dir=Library.directory.appendingPathComponent(".preview-"+UUID().uuidString,isDirectory:true)
        let fm=FileManager.default
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:dir) }
        func put(_ path:String,_ data:Data) throws {
            let target=dir.appendingPathComponent(path)
            try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
            try data.write(to:target)
        }
        func json(_ path:String,_ object:[String:Any]) throws {
            try put(path,try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys]))
        }
        func save(_ key:String,_ shape:[Int],_ dtype:String,_ data:Data) throws {
            try json(key+"/.zarray",["zarr_format":2,"shape":shape,"chunks":shape,"dtype":dtype,
                "compressor":NSNull(),"fill_value":0,"order":"C","filters":NSNull()])
            try put(key+(shape.count==2 ? "/0.0":"/0"),data)
        }
        for group in ["","obsm/","obs/"] { try json(group+".zgroup",["zarr_format":2]) }
        try json(".zattrs",["cellglass_source":url.absoluteString,"cellglass_etag":etag,"map_only":true])
        for (name,a) in arrays {
            let width=a.shape.count==2 ? a.shape[1]:1
            let blockWidth=a.block.count==2 ? a.block[1]:1
            let size=Int(String(a.dtype.last!))!
            let tileBytes=a.block[0]*blockWidth*size
            guard width<=2,blockWidth<=2,tileBytes<=64<<20,a.shape[0]*width*size<=128<<20 else { throw Self.changed }
            var data=Data(count:a.shape[0]*width*size)
            var block=Data(count:tileBytes)
            var verified=Set<Int>()
            try data.withUnsafeMutableBytes { (dst:UnsafeMutableRawBufferPointer) in
                for t in a.tiles {
                    guard let i=ranges.firstIndex(where:{$0[0]<=t[0] && t[0]+t[1]<=$0[1]}),
                          let part=parts[i],part.count==ranges[i][1]-ranges[i][0] else { throw Self.changed }
                    let start=t[0]-ranges[i][0]
                    let row=t[2]*a.block[0],col=t.count==4 ? t[3]*blockWidth:0
                    guard row<a.shape[0],col<width,verified.insert(row*width+col).inserted else { throw Self.changed }
                    let h=min(a.shape[0]-row,a.block[0]),w=min(width-col,blockWidth)
                    try part.withUnsafeBytes { (src:UnsafeRawBufferPointer) in
                        try block.withUnsafeMutableBytes { (tmp:UnsafeMutableRawBufferPointer) in
                            let p=src.baseAddress!+start
                            if a.zlib {
                                var n=0
                                guard glass_decompress("zlib",p,t[1],tmp.baseAddress,tileBytes,&n),n==tileBytes else { throw Self.changed }
                            } else {
                                guard t[1]==tileBytes else { throw Self.changed }
                                memcpy(tmp.baseAddress!,p,tileBytes)
                            }
                            let target=dst.baseAddress!+(row*width+col)*size
                            if w==width,blockWidth==width { memcpy(target,tmp.baseAddress!,h*width*size) }
                            else if a.dtype=="<f4" && w==1 {
                                guard glass_unpack_column(tmp.baseAddress,h,blockWidth,24,target,width,NumberFormat.float.rawValue) else { throw Self.changed }
                            } else {
                                for y in 0..<h { memcpy(target+y*width*size,tmp.baseAddress!+y*blockWidth*size,w*size) }
                            }
                        }
                    }
                }
            }
            guard verified.count==((a.shape[0]+a.block[0]-1)/a.block[0])*((width+blockWidth-1)/blockWidth) else {throw Self.changed}
            try save(name,a.shape,a.dtype,data)
            if let names=a.labels {
                let field=String(name.dropLast("codes".count))
                try json(field+".zgroup",["zarr_format":2])
                let span=max(1,names.map{$0.utf8.count}.max() ?? 0)
                var blob=Data()
                for s in names {
                    blob.append(contentsOf:s.utf8)
                    blob.append(Data(count:span-s.utf8.count))
                }
                try save(field+"categories",[names.count],"|S"+String(span),blob)
            }
        }
        try put(".cellglass-ready",Data(etag.utf8))
        guard !entry.previewSaved else { return }
        try fm.moveItem(at:dir,to:entry.previewURL)
    }
}

/// Data delegate rejects a full response before receiving its body. File
/// revisions, range boundaries and total size must match the shipped index.
final class PreviewJob:NSObject,URLSessionDataDelegate,@unchecked Sendable {
    let item:Entry
    private let plan:PreviewPlan
    private let queue=OperationQueue()
    private var session:URLSession!
    private var parts=[Int:Data]()
    private var received=0,finished=0
    private var indices=[Int:Int]()
    private var stopped=false
    private let update:(Double)->Void
    private let complete:(String?)->Void
    init(_ item:Entry,_ plan:PreviewPlan,update:@escaping(Double)->Void,complete:@escaping(String?)->Void) {
        self.item=item;self.plan=plan;self.update=update;self.complete=complete
        super.init()
        queue.maxConcurrentOperationCount=1
        queue.qualityOfService = .userInitiated
        let config=URLSessionConfiguration.ephemeral
        config.urlCache=nil;config.httpShouldSetCookies=false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource=180
        config.httpMaximumConnectionsPerHost=4
        session=URLSession(configuration:config,delegate:self,delegateQueue:queue)
    }
    func start() {
        queue.addOperation { [self] in
            do {
                try plan.validate(item)
                for (index,r) in plan.ranges.enumerated() {
                    var req=URLRequest(url:plan.url)
                    req.setValue("bytes=\(r[0])-\(r[1]-1)",forHTTPHeaderField:"Range")
                    req.setValue(plan.etag,forHTTPHeaderField:"If-Match")
                    req.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
                    let task=session.dataTask(with:req)
                    indices[task.taskIdentifier]=index
                    parts[index]=Data(capacity:r[1]-r[0])
                    task.resume()
                }
            } catch { finish(error) }
        }
    }
    func cancel() {
        queue.addOperation { [self] in stopped=true; session.invalidateAndCancel() }
    }
    private func finish(_ error:Error?) {
        if stopped { return }
        stopped=true
        session.invalidateAndCancel()
        DispatchQueue.main.async { [complete] in complete(error?.localizedDescription) }
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,
                    completionHandler:@escaping(URLSession.ResponseDisposition)->Void) {
        guard !stopped,let i=indices[dataTask.taskIdentifier],let http=response as? HTTPURLResponse else {
            completionHandler(.cancel); return
        }
        let r=plan.ranges[i]
        let range="bytes \(r[0])-\(r[1]-1)/\(item.bytes)"
        guard http.statusCode==206,http.url?.scheme=="https",http.value(forHTTPHeaderField:"Content-Range")==range,
              http.value(forHTTPHeaderField:"ETag")==plan.etag else {
            completionHandler(.cancel);finish(PreviewPlan.changed);return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
        guard !stopped,let i=indices[dataTask.taskIdentifier] else {return}
        let r=plan.ranges[i]
        guard parts[i]!.count+data.count<=r[1]-r[0] else {finish(PreviewPlan.changed);return}
        parts[i]!.append(data)
        received+=data.count
        let progress=Double(received)/Double(plan.bytes)
        DispatchQueue.main.async { [update] in update(progress) }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        guard !stopped,let i=indices[task.taskIdentifier] else {return}
        if let error {finish(error);return}
        let r=plan.ranges[i]
        guard parts[i]?.count==r[1]-r[0] else {finish(PreviewPlan.changed);return}
        finished+=1
        if finished==plan.ranges.count {
            do {try plan.install(parts,for:item);finish(nil)}
            catch {finish(error)}
        }
    }
}
