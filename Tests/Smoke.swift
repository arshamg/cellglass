import Foundation
import MetalKit
import AppKit

@main
struct Smoke {
    static func main() {
        setbuf(stdout,nil)
        do { try run() } catch { print(error); exit(1) }
    }
    static func run() throws {
        let gpu=try GPU()
        print(gpu.device.name)
        for path in CommandLine.arguments.dropFirst() {
            let start=ProcessInfo.processInfo.systemUptime
            let reader=try Reader(url:URL(fileURLWithPath:path))
            let loaded=try reader.initial()
            let current=ProcessInfo.processInfo.systemUptime
            print(path,loaded.info.count, loaded.info.featureCount,loaded.color.field,loaded.color.groups.count,loaded.map.bounds,current-start)
            let renderer=PlotRenderer(gpu)
            let scene=SceneData(map:loaded.map,color:loaded.color,mask:nil,focus:-1,style:Style(),camera:Camera())
            let png=try renderer.png(scene,size:CGSize(width:1000,height:780),scale:1)
            try png.write(to:URL(fileURLWithPath:".work/\(loaded.info.title).png"))
            let names=try reader.features()
            print("First feature",names.first?.label ?? "none","first row",try reader.name(at:0))
            if !names.isEmpty {
                let t=ProcessInfo.processInfo.systemUptime
                let c=try reader.expression([0],layer:loaded.info.matrix)[0]
                print("Expression",c.low,c.high,"time",ProcessInfo.processInfo.systemUptime-t)
            }
        }
    }
}
