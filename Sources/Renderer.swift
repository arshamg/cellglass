import AppKit
import MetalKit
import SwiftUI

typealias RGBA = SIMD4<Float>
enum Palette {
    static let dark = RGBA(0.061,0.086,0.133,1)
    static let light = RGBA(0.978,0.981,0.99,1)
    static let hues: [RGBA] = [
        0x54D8C5,0x9AB2FF,0xF7CF62,0xFF9281,0xBA98FF,0x68BDF7,0xE78ACC,0xA3D77C,
        0xF4AC5C,0x7CE2F3,0x8A99FC,0xE992AA,0xA6E3CC,0xEFDA9C,0xCE94EF,0x5EBCC3,
        0xED727F,0xF7C278,0x6AABFF,0xD6D974,0x9987E7,0x77C798,0xC38C71,0xBFBBF9,
        0xC881B1,0xC1EAEC,0x94A5BC,0xF199CC,0x93D8FB,0xCFAB89,0xF6AA87,0xCBC7EB
    ].map(rgb)
    static let warm = [0x344563,0x4C66B6,0x9B71D9,0xEB86A2,0xFCAD69,0xFCE986].map(rgb)
    static let ocean = [0x314563,0x4559A6,0x447FBF,0x47BAAE,0x9AE497,0xF9ED8C].map(rgb)
    static let rose = [0xECEAF8,0xC2BAEB,0x8387D1,0x954A9B,0xBB426D,0x901138].map(rgb)
    static func rgb(_ bits: Int) -> RGBA {
        RGBA(Float(bits>>16)/255, Float((bits>>8)&255)/255, Float(bits&255)/255,1)
    }
    static func group(_ i:Int,light:Bool) -> RGBA {
        var c=hues[i % hues.count]
        if i>=hues.count {
            let hue=(Double(i)*0.618033988749895).truncatingRemainder(dividingBy:1)
            let nc=NSColor(srgbRed:0,green:0,blue:0,alpha:1)
            let color=NSColor(calibratedHue:hue,saturation:0.48+0.10*Double(i%3),brightness:0.83+0.07*Double(i%3),alpha:1).usingColorSpace(.sRGB) ?? nc
            c=RGBA(Float(color.redComponent),Float(color.greenComponent),Float(color.blueComponent),1)
        }
        if light { c=RGBA(max(0,c.x*1.05-0.21),max(0,c.y*1.05-0.23),max(0,c.z*1.05-0.19),1) }
        return c
    }
    static func gradient(light:Bool,scheme:Int) -> [RGBA] {
        if light && scheme==0 { return rose }
        return scheme==1 ? ocean:warm
    }
}
extension Color {
    init(_ v: RGBA) { self.init(.sRGB,red:Double(v.x),green:Double(v.y),blue:Double(v.z),opacity:Double(v.w)) }
}

struct Camera: Equatable {
    var zoom: Float=1
    var yaw:Float=0
    var pitch:Float=0
    var offset=SIMD2<Float>.zero  // world units relative to fitted center
    func scale(_ map: Embedding,_ size: CGSize) -> Float {
        max(1e-32,min(Float(size.width)/map.width,Float(size.height)/map.height)*(map.scatter==nil ? 0.89:0.81)*zoom)
    }
    func world(_ p: CGPoint,_ map: Embedding,_ size: CGSize) -> SIMD2<Float> {
        let v=SIMD2(Float(p.x-size.width/2),Float(size.height/2-p.y))
        return map.center+offset+v/scale(map,size)
    }
    func screen(_ p: SIMD2<Float>,_ map: Embedding,_ size: CGSize) -> CGPoint {
        let v=(p-map.center-offset)*scale(map,size)
        return CGPoint(x:size.width/2+CGFloat(v.x),y:size.height/2-CGFloat(v.y))
    }
    mutating func magnify(_ delta: Float, at p: CGPoint,_ map: Embedding,_ size: CGSize) {
        let before=world(p,map,size)
        zoom=min(2000,max(0.25,zoom*delta))
        offset += before-world(p,map,size)
    }
}

struct Style: Equatable {
    var size: Float=1
    var alpha: Float=0.8
    var light=false
    var labels=false
    var scheme=0
    var logarithmic=false
    var individualSprites=false
    var hideOthers=false
    var background: RGBA { light ? Palette.light:Palette.dark }
    func diameter(_ count: Int,_ zoom: Float) -> Float {
        let fitted = min(8,max(1.4,860/sqrt(Float(count))))
        return min(56,max(0.8,fitted*size*pow(zoom,0.32)))
    }
}
struct SceneData {
    let map: Embedding
    let color: Coloring
    let mask: Selection?
    let focus: Int
    let style: Style
    let camera: Camera
    var foreground: Bool { color.gene != nil && color.low==0 && color.high>0 && mask==nil && focus<0 }
    var isolate:Bool { style.hideOthers && (mask != nil || focus>=0) }
    var separate: Bool { mask != nil || focus>=0 || foreground }
}
struct Uniforms {
    let camera: RGBA,paint: RGBA,options: RGBA,background: RGBA,mode: RGBA
}

final class GPU {
    static let shared=Result { try GPU() }
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let spatial:MTLRenderPipelineState
    let depthState:MTLDepthStencilState
    let binning: MTLComputePipelineState
    let shade: MTLRenderPipelineState
    let empty: MTLBuffer

    init() throws {
        guard let d=MTLCreateSystemDefaultDevice(),let q=d.makeCommandQueue(),
              let e=d.makeBuffer(length:16,options:.storageModeShared) else { throw GlassError("Metal is unavailable. Open Cellglass in a local Mac session.") }
        device=d; queue=q; empty=e
        let library: MTLLibrary
        if let u=Bundle.main.url(forResource:"Cells",withExtension:"metallib") {
            library=try d.makeLibrary(URL:u)
        } else {
            let url=Bundle.main.url(forResource:"Cells",withExtension:"metal") ?? URL(fileURLWithPath:"Resources/Cells.metal")
            let options=MTLCompileOptions()
            options.mathMode = .safe // coordinates with missing values must be culled
            library=try d.makeLibrary(source:String(contentsOf:url,encoding:.utf8),options:options)
        }
        let p=MTLRenderPipelineDescriptor()
        p.label="Cellglass • embeddings"
        let constants=MTLFunctionConstantValues()
        var volume=false
        constants.setConstantValue(&volume,type:.bool,index:0)
        p.vertexFunction=try library.makeFunction(name:"cell_vertex",constantValues:constants)
        p.fragmentFunction=library.makeFunction(name:"cell_fragment")
        let c=p.colorAttachments[0]!
        c.pixelFormat = .bgra8Unorm
        c.isBlendingEnabled=true
        c.sourceRGBBlendFactor = .sourceAlpha
        c.destinationRGBBlendFactor = .oneMinusSourceAlpha
        c.sourceAlphaBlendFactor = .one
        c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline=try d.makeRenderPipelineState(descriptor:p)
        volume=true
        constants.setConstantValue(&volume,type:.bool,index:0)
        p.vertexFunction=try library.makeFunction(name:"cell_vertex",constantValues:constants)
        p.fragmentFunction=library.makeFunction(name:"spatial_fragment")
        p.depthAttachmentPixelFormat = .depth32Float
        p.label="Cellglass • depth-tested 3D points"
        spatial=try d.makeRenderPipelineState(descriptor:p)
        let depthDesc=MTLDepthStencilDescriptor()
        depthDesc.depthCompareFunction = .lessEqual
        depthDesc.isDepthWriteEnabled=true
        guard let depth=d.makeDepthStencilState(descriptor:depthDesc) else {throw GlassError("Couldn’t prepare the 3D depth test.")}
        depthState=depth
        p.depthAttachmentPixelFormat = .invalid
        guard let place=library.makeFunction(name:"place_cells") else { throw GlassError("Missing Metal point-placement kernel.") }
        binning=try d.makeComputePipelineState(function:place)
        p.label="Cellglass • per-pixel compositing"
        p.vertexFunction=library.makeFunction(name:"cover")
        p.fragmentFunction=library.makeFunction(name:"shade_cells")
        c.isBlendingEnabled=false
        shade=try d.makeRenderPipelineState(descriptor:p)
    }
}

final class PlotRenderer {
    let gpu: GPU
    private var xyID: ObjectIdentifier?,valueID: ObjectIdentifier?,maskID: ObjectIdentifier?
    private var xy: MTLBuffer?,values: MTLBuffer?,mask: MTLBuffer?,colors: MTLBuffer?
    private var paletteID = ""
    // Integer pans only move the visible rectangle. Color remains a separate
    // pass. A field is part of the key only if it determines point priority.
    private struct GridKey: Equatable {
        let map: ObjectIdentifier
        let mask, priority: ObjectIdentifier?
        let focus: Int
        let isolate: Bool
        let size: SIMD2<Int32>
        let scale: Float
        let center,phase: SIMD2<Float>
    }
    private struct Screen {
        let dimensions: SIMD4<UInt32>
        let origin, viewSize: SIMD2<Int32>
        let shift, base: SIMD2<Float>
    }
    private var gridKey: GridKey?
    private var gridBase = SIMD2<Float>.zero
    private var bins: MTLBuffer?
    #if CAPTURE
    private(set) var reusedGrid=false
    #endif
    private var z:MTLBuffer?
    private var depthSurface:MTLTexture?
    #if CAPTURE
    // NSView.cacheDisplay cannot see a Metal surface. In screenshot tests
    // copy this draw's actual drawable before handing it to the compositor.
    private(set) var frameImage:NSImage?
    private func capture(_ cmd:MTLCommandBuffer,_ drawable:CAMetalDrawable) -> ()->Void {
        let tex=drawable.texture,w=tex.width,h=tex.height
        let pitch=((w*4+255)/256)*256
        guard let blit=cmd.makeBlitCommandEncoder(),let buf=gpu.device.makeBuffer(length:pitch*h,options:.storageModeShared) else { return {} }
        blit.copy(from:tex,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),
                  sourceSize:MTLSize(width:w,height:h,depth:1),to:buf,destinationOffset:0,destinationBytesPerRow:pitch,destinationBytesPerImage:pitch*h)
        blit.endEncoding()
        return {
            cmd.waitUntilCompleted()
            let bytes=Data(bytes:buf.contents(),count:pitch*h)
            let provider=CGDataProvider(data:bytes as CFData)!
            let image=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:pitch,
                space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedFirst.rawValue)),
                provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)!
            self.frameImage=NSImage(cgImage:image,size:NSSize(width:w,height:h))
        }
    }
    #endif
    init(_ gpu: GPU) { self.gpu=gpu }
    func prepare(_ s: SceneData) throws {
        if xyID != s.map.id {
            xy=s.map.xy.shared(on:gpu.device); xyID=s.map.id
            z=s.map.depth?.values.shared(on:gpu.device)
            if s.map.depth==nil {depthSurface=nil}
        }
        if valueID != s.color.id { values=s.color.values.shared(on:gpu.device); valueID=s.color.id }
        if let selection=s.mask {
            if maskID != ObjectIdentifier(selection) {
                mask=selection.shared(on:gpu.device); maskID=ObjectIdentifier(selection)
            }
        } else { mask=gpu.empty; maskID=nil }
        let key="\(s.style.light)-\(s.style.scheme)-\(s.color.groups.count)"
        if key != paletteID {
            let palette=s.color.isCategorical ? s.color.groups.map { Palette.group($0.id,light:s.style.light) }
                                              : Palette.gradient(light:s.style.light,scheme:s.style.scheme)
            colors=palette.withUnsafeBytes { gpu.device.makeBuffer(bytes:$0.baseAddress!,length:$0.count,options:.storageModeShared) }
            paletteID=key
        }
        guard xy != nil,values != nil,mask != nil,colors != nil else { throw GlassError("Metal couldn’t map these buffers. Close another large window and try again.") }
    }

    func render(_ s: SceneData, to texture: MTLTexture, scale: CGFloat, moving: Bool,
                drawable: CAMetalDrawable? = nil, completed: (() -> Void)? = nil) throws -> MTLCommandBuffer {
        try prepare(s)
        let pass=MTLRenderPassDescriptor()
        let color=pass.colorAttachments[0]!
        color.texture=texture
        color.loadAction = .clear
        color.storeAction = .store
        let bg=s.style.background
        color.clearColor=MTLClearColor(red:Double(bg.x),green:Double(bg.y),blue:Double(bg.z),alpha:1)
        let diameter=s.style.diameter(s.map.cells,s.camera.zoom)*Float(scale)
        if s.map.depth==nil && s.map.cells>=750_000 && !s.style.individualSprites && diameter<=6.0 {
            return try composite(s,pass:pass,texture:texture,diameter:diameter,drawable:drawable,completed:completed)
        }
        gridKey=nil; bins=nil
        if s.map.depth != nil {
            if depthSurface?.width != texture.width || depthSurface?.height != texture.height {
                let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.depth32Float,width:texture.width,height:texture.height,mipmapped:false)
                desc.usage = .renderTarget;desc.storageMode = .private
                depthSurface=gpu.device.makeTexture(descriptor:desc)
            }
            guard let depthSurface,z != nil else {throw GlassError("Couldn’t allocate the 3D view.")}
            pass.depthAttachment.texture=depthSurface
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .dontCare
            pass.depthAttachment.clearDepth=1
        }
        guard let cmd=gpu.queue.makeCommandBuffer(),let enc=cmd.makeRenderCommandEncoder(descriptor:pass) else { throw GlassError("Couldn’t start Metal rendering.") }
        enc.setRenderPipelineState(s.map.depth==nil ? gpu.pipeline:gpu.spatial)
        if let depth=s.map.depth {
            var matrix=Rotation(s.camera,depth)
            enc.setDepthStencilState(gpu.depthState)
            enc.setVertexBuffer(z,offset:0,index:5)
            enc.setVertexBytes(&matrix,length:MemoryLayout<Rotation>.stride,index:6)
        }
        enc.setVertexBuffer(xy,offset:s.map.xy.offset,index:0)
        enc.setVertexBuffer(values,offset:0,index:1)
        enc.setVertexBuffer(mask,offset:0,index:2)
        enc.setVertexBuffer(colors,offset:0,index:4)
        let center=s.map.center+s.camera.offset
        let pixels=CGSize(width:texture.width,height:texture.height)
        let k=s.camera.scale(s.map,pixels)
        let n=s.map.cells
        let range=s.color.high-s.color.low
        for order in (s.isolate ? 2...2 : (s.separate ? 1...2:0...0)) {
            var u=Uniforms(camera:[center.x,center.y,2*k/Float(texture.width),2*k/Float(texture.height)],
                           paint:[diameter,s.style.alpha,s.color.low,range>0 ? 1/range:0],
                           options:[Float(s.color.groups.count),Float(s.focus),s.mask==nil ? 0:1,s.isolate ? 1:0],
                           background:bg,mode:[s.style.light ? 1:0,s.foreground ? 1:0,Float(order),s.style.logarithmic ? 1:0])
            enc.setVertexBytes(&u,length:MemoryLayout<Uniforms>.stride,index:3)
            enc.drawPrimitives(type:.point,vertexStart:0,vertexCount:n)
        }
        enc.endEncoding()
        #if CAPTURE
        let snapshot=drawable.map{ capture(cmd,$0) }
        #endif
        if let drawable { cmd.present(drawable) }
        if let completed { cmd.addCompletedHandler { _ in completed() } }
        cmd.commit()
        #if CAPTURE
        snapshot?()
        #endif
        return cmd
    }

    // All commands that reuse bins run on this one ordered command queue.
    private func composite(_ s:SceneData,pass:MTLRenderPassDescriptor,texture:MTLTexture,diameter:Float,
                           drawable:CAMetalDrawable?,completed:(()->Void)?) throws -> MTLCommandBuffer {
        let width=texture.width,height=texture.height
        let pad=min(192,min(width,height)/8)
        let columns=width+2*pad,rows=height+2*pad
        let length=columns*rows*4
        if bins?.length != length {
            gridKey=nil
            bins=gpu.device.makeBuffer(length:length,options:.storageModePrivate)
        }
        guard let bins,let cmd=gpu.queue.makeCommandBuffer() else { throw GlassError("Couldn’t allocate screen buffers.") }
        let center=s.map.center
        let k=s.camera.scale(s.map,CGSize(width:width,height:height))
        // Split the physical pixel offset into its integer translation and
        // subpixel phase. Quantize to 1/256 px so round-off from unprojecting
        // mouse events cannot invalidate an otherwise exact integer pan.
        let pan=s.camera.offset*SIMD2<Float>(k,-k)
        let quantized=(pan*Float(256)).rounded(.toNearestOrEven)/Float(256)
        let whole=quantized.rounded(.down)
        let phase=quantized-whole
        let size=SIMD2<Int32>(Int32(width),Int32(height))
        let priority=(s.foreground || s.focus>=0) ? s.color.id:nil
        let key=GridKey(map:s.map.id,mask:maskID,priority:priority,focus:s.focus,
                        isolate:s.isolate,size:size,scale:k,center:center,phase:phase)
        let delta=whole-gridBase
        let hit=key==gridKey && delta.x>=0 && delta.y>=0 && delta.x<=Float(pad*2) && delta.y<=Float(pad*2)
        #if CAPTURE
        reusedGrid=hit
        #endif
        let origin=hit ? SIMD2<Int32>(Int32(delta.x),Int32(delta.y)):SIMD2<Int32>(repeating:Int32(pad))
        let base=hit ? gridBase:whole-SIMD2<Float>(repeating:Float(pad))
        var screen=Screen(dimensions:[UInt32(columns),UInt32(rows),UInt32(s.map.cells),0],
                          origin:origin,viewSize:size,shift:SIMD2<Float>(size)*0.5-phase,base:base)
        let range=s.color.high-s.color.low
        var u=Uniforms(camera:[center.x,center.y,k,-k],
                       paint:[diameter,s.style.alpha,s.color.low,range>0 ? 1/range:0],
                       options:[Float(s.color.groups.count),Float(s.focus),s.mask==nil ? 0:1,s.isolate ? 1:0],
                       background:s.style.background,mode:[s.style.light ? 1:0,s.foreground ? 1:0,0,s.style.logarithmic ? 1:0])
        if !hit {
            guard let clear=cmd.makeBlitCommandEncoder() else {throw GlassError("Couldn’t clear the screen buffer.")}
            clear.fill(buffer:bins,range:0..<length,value:0)
            clear.endEncoding()
            guard let compute=cmd.makeComputeCommandEncoder() else { throw GlassError("Metal compute is unavailable.") }
            compute.setComputePipelineState(gpu.binning)
            compute.setBuffer(xy,offset:s.map.xy.offset,index:0)
            compute.setBuffer(values,offset:0,index:1)
            compute.setBuffer(mask,offset:0,index:2)
            compute.setBytes(&u,length:MemoryLayout<Uniforms>.stride,index:3)
            compute.setBuffer(bins,offset:0,index:4)
            compute.setBytes(&screen,length:MemoryLayout<Screen>.stride,index:5)
            compute.dispatchThreads(MTLSize(width:s.map.cells,height:1,depth:1),
                                    threadsPerThreadgroup:MTLSize(width:min(256,gpu.binning.maxTotalThreadsPerThreadgroup),height:1,depth:1))
            compute.endEncoding()
        }
        pass.colorAttachments[0].loadAction = .dontCare
        guard let enc=cmd.makeRenderCommandEncoder(descriptor:pass) else { throw GlassError("Couldn’t start the compositing pass.") }
        enc.setRenderPipelineState(gpu.shade)
        enc.setFragmentBuffer(bins,offset:0,index:0)
        enc.setFragmentBuffer(values,offset:0,index:1)
        enc.setFragmentBytes(&screen,length:MemoryLayout<Screen>.stride,index:2)
        enc.setFragmentBytes(&u,length:MemoryLayout<Uniforms>.stride,index:3)
        enc.setFragmentBuffer(colors,offset:0,index:4)
        enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        enc.endEncoding()
        gridKey=key; gridBase=base
        #if CAPTURE
        let snapshot=drawable.map{ capture(cmd,$0) }
        #endif
        if let drawable { cmd.present(drawable) }
        if let completed { cmd.addCompletedHandler { _ in completed() } }
        cmd.commit()
        #if CAPTURE
        snapshot?()
        #endif
        return cmd
    }

    func texture(width: Int,height: Int) throws -> MTLTexture {
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
        desc.storageMode = .shared
        desc.usage=[.renderTarget,.shaderRead]
        guard let t=gpu.device.makeTexture(descriptor:desc) else { throw GlassError("Couldn’t allocate the export image.") }
        return t
    }

    func png(_ s: SceneData, size: CGSize, scale: CGFloat=2) throws -> Data {
        let w=max(1,Int(size.width*scale)),h=max(1,Int(size.height*scale))
        let t=try texture(width:w,height:h)
        let cmd=try render(s,to:t,scale:scale,moving:false); cmd.waitUntilCompleted()
        if let error=cmd.error { throw error }
        var bytes=Data(count:w*h*4)
        bytes.withUnsafeMutableBytes { t.getBytes($0.baseAddress!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0) }
        guard let provider=CGDataProvider(data:bytes as CFData),
              let image=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,
                                space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                bitmapInfo:CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedFirst.rawValue)),
                                provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent),
              let png=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {
            throw GlassError("Couldn’t encode the plot as PNG.")
        }
        return png
    }
}
