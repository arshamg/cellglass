import Foundation

// Keep the process alive so loader overhead cannot dominate a short operation.
// A fresh reader per command ensures the first gene is genuinely uncached.
@main
enum PairTest {
    static func main() throws {
        setbuf(stdout,nil)
        while let path=readLine() {
            try autoreleasepool {
                let file=URL(fileURLWithPath:path)
                func time()->Double { ProcessInfo.processInfo.systemUptime }
                let t0=time()
                let r=try Reader(url:file)
                let a=try r.initial()
                let t1=time()
                _=try r.features()
                let t2=time()
                let g=try r.expression([0],layer:a.info.matrix)[0]
                let t3=time()
                let same=try r.expression([0],layer:a.info.matrix)[0]
                let t4=time()
                precondition(g.id==same.id)
                let checksums=[a.map.xy,a.color.values,g.values].map {glass_checksum($0.pointer,$0.count*4)}
                let row:[String:Any]=["points":a.map.cells,"checksums":checksums,
                    "map_ms":(t1-t0)*1000,"names_ms":(t2-t1)*1000,
                    "column_ms":(t3-t2)*1000,"repeat_ms":(t4-t3)*1000]
                let d=try JSONSerialization.data(withJSONObject:row)
                print(String(decoding:d,as:UTF8.self))
            }
        }
    }
}
