import Foundation
import MetalKit

// Evaluate the redraw cost of a complete pan without relying on a window
// server. Both paths finish a GPU command before stopping the clock. Copying
// and comparing the resulting drawable bytes is outside the measurement.
@main
enum GridTiming {
    static func main() throws {
        let gpu=try GPU()
        for arg in CommandLine.arguments.dropFirst() {
            try run(gpu,URL(fileURLWithPath:arg))
        }
    }
    static func run(_ gpu:GPU,_ file:URL) throws {
        let r=try Reader(url:file)
        let atlas=try r.initial()
        let w=1744,h=1384,count=120
        let size=CGSize(width:w,height:h)
        let k=Camera().scale(atlas.map,size)
        let cached=PlotRenderer(gpu),rebuild=PlotRenderer(gpu)
        let a=try cached.texture(width:w,height:h)
        let b=try rebuild.texture(width:w,height:h)
        var out=[UInt32](repeating:0,count:w*h),ref=out
        var rows=[[String:Any]]()
        func view(_ dx:Float)->SceneData {
            let camera=Camera(offset:SIMD2<Float>(dx/k,0))
            return SceneData(map:atlas.map,color:atlas.color,mask:nil,focus:-1,style:Style(),camera:camera)
        }
        @discardableResult
        func draw(_ plot:PlotRenderer,_ tex:MTLTexture,_ scene:SceneData) throws ->(Double,Double) {
            let start=CACurrentMediaTime()
            let cmd=try plot.render(scene,to:tex,scale:2,moving:true)
            cmd.waitUntilCompleted()
            let stop=CACurrentMediaTime()
            if let error=cmd.error {throw error}
            return ((stop-start)*1000,(cmd.gpuEndTime-cmd.gpuStartTime)*1000)
        }
        func read(_ texture:MTLTexture,_ result:inout [UInt32]) {
            result.withUnsafeMutableBytes {
                texture.getBytes($0.baseAddress!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
            }
        }
        try draw(cached,a,view(0))
        try draw(rebuild,b,view(0))
        for i in 1...count {
            try autoreleasepool {
                let x=Float(4*i)
                let pose=view(x)
                // Deliberately change subpixel alignment on the second
                // renderer between samples to force rebuilding its grid.
                try draw(rebuild,b,view(x+0.25))
                let normal,baseline:(Double,Double)
                if i%2==0 {
                    normal=try draw(cached,a,pose)
                    baseline=try draw(rebuild,b,pose)
                } else {
                    baseline=try draw(rebuild,b,pose)
                    normal=try draw(cached,a,pose)
                }
                guard !rebuild.reusedGrid else {throw GlassError("Failed to force grid rebuild.")}
                read(a,&out)
                read(b,&ref)
                guard out==ref && out.contains(where:{$0 != out[0]}) else {throw GlassError("Image mismatch at frame \(i)")}
                let row:[String:Any]=["frame":i,"ms":normal.0,"gpu_ms":normal.1,"rebuild_ms":baseline.0,
                                      "rebuild_gpu_ms":baseline.1,"hit":cached.reusedGrid]
                rows.append(row)
            }
        }
        let label=file.deletingPathExtension().lastPathComponent
        let hits=rows.filter{$0["hit"] as? Bool==true}.count
        guard hits>0 && hits<count else {throw GlassError("Expected a mix of grid reads and rebuilds.")}
        let result:[String:Any]=["file":file.lastPathComponent,"n":atlas.map.cells,"width":w,"height":h,
                                 "hits":hits,"checked":count,"trials":rows]
        let json=try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys])
        try json.write(to:URL(fileURLWithPath:".work/gridtiming-\(label).json"),options:.atomic)
        print(label,hits,"reuses, all",count,"full frames match")
    }
}
