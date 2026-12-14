import AppKit
import MetalKit
import SwiftUI

// No display timer: MTKView sleeps until an input, data or size change.
final class PointView: MTKView {
    private let renderer: PlotRenderer
    weak var model: Explorer?
    var genes=false
    private var viewport:Viewport? { genes ? model?.geneViewport:model?.viewport }
    var data: SceneData?
    var moving=false
    private var down=CGPoint.zero
    private var original=Camera()
    private var mode=PointerMode.pan
    private var path=[CGPoint]()
    private var drawn=false
    private var lastGestureFrame:CFTimeInterval=0
    private var turning=false
    private let outline=CAShapeLayer()
    private var lastError: String?
    #if CAPTURE
    var frameCount=0
    var presentedCount=0
    var captured: NSImage?
    #endif

    init(gpu:GPU) {
        renderer=PlotRenderer(gpu)
        super.init(frame:.zero,device:gpu.device)
        colorPixelFormat = .bgra8Unorm
        enableSetNeedsDisplay=true; isPaused=true
        autoResizeDrawable=true; framebufferOnly=true
        #if CAPTURE
        framebufferOnly=false
        #endif
        wantsLayer=true
        layer?.isOpaque=true
        (layer as? CAMetalLayer)?.maximumDrawableCount=2
        layer?.backgroundColor=NSColor(Color(Palette.dark)).cgColor
        outline.fillColor=NSColor.systemCyan.withAlphaComponent(0.12).cgColor
        outline.strokeColor=NSColor.systemCyan.cgColor
        outline.lineWidth=1.5; outline.lineDashPattern=[4,3]
        layer?.addSublayer(outline)
        setAccessibilityLabel("Cell embedding. Scroll or pinch to zoom. Drag to pan or select. Double-click to fit.")
        setAccessibilityRole(.image)
    }
    required init(coder:NSCoder) { fatalError("Use init(gpu:)") }
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        addCursorRect(bounds,cursor:genes || model?.tool == .pan ? .openHand:.crosshair)
    }
    func display(_ next: SceneData, moving:Bool) {
        let needs=data?.map.id != next.map.id || data?.color.id != next.color.id ||
            data?.mask !== next.mask || data?.focus != next.focus || data?.camera != next.camera ||
            data?.style != next.style
        self.moving=moving
        data=next
        if needs { needsDisplay=true }
    }
    override func layout() {
        super.layout()
        viewport?.plotSize=bounds.size
        CATransaction.begin(); CATransaction.setDisableActions(true)
        outline.frame=bounds
        CATransaction.commit()
        needsDisplay=true
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let data,bounds.width>0,bounds.height>0,let drawable=currentDrawable else { return }
        do {
            let scale=CGFloat(drawable.texture.width)/bounds.width
            #if CAPTURE
            drawable.addPresentedHandler { [weak self] _ in DispatchQueue.main.async { self?.presentedCount+=1 } }
            #endif
            #if LATENCY
            let clock=LaunchClock.watch(drawable,view:self,scene:data)
            #endif
            let command=try renderer.render(data,to:drawable.texture,scale:scale,moving:moving,drawable:drawable)
            #if LATENCY
            clock?.command=command
            #else
            _=command
            #endif
            #if CAPTURE
            captured=renderer.frameImage; frameCount+=1
            #endif
        } catch {
            if lastError != error.localizedDescription {
                lastError=error.localizedDescription
                DispatchQueue.main.async { [weak self] in self?.model?.error=error.localizedDescription }
            }
        }
    }
    private func location(_ e:NSEvent) -> CGPoint { convert(e.locationInWindow,from:nil) }
    override func mouseDown(with event:NSEvent) {
        window?.makeFirstResponder(self)
        guard let m=model else { return }
        if event.clickCount==2 { if genes { viewport?.fit() } else { m.reset() }; return }
        guard let viewport else { return }
        original=viewport.camera; down=location(event); drawn=false
        mode=genes ? .pan : (event.modifierFlags.contains(.shift) ? .box : (event.modifierFlags.contains(.option) ? .lasso:m.tool))
        turning=data?.map.depth != nil && mode == .pan && !event.modifierFlags.contains(.command)
        path=[down]
        if mode == .pan { NSCursor.closedHand.set() }
    }
    override func mouseDragged(with event:NSEvent) {
        guard let viewport,let data,!path.isEmpty else { return }
        let point=location(event)
        if !drawn && hypot(point.x-down.x,point.y-down.y)<3 { return }
        drawn=true
        if mode == .pan {
            var camera=original
            if turning {
                camera.yaw+=Float(point.x-down.x)*0.009
                camera.pitch=min(.pi/2,max(-.pi/2,camera.pitch+Float(point.y-down.y)*0.009))
            } else {
                camera.offset += original.world(down,data.map,bounds.size)-original.world(point,data.map,bounds.size)
            }
            handleGesture(camera,viewport)
            return
        }
        let trace=CGMutablePath()
        if mode == .box {
            path=[down,point]
            trace.addRect(CGRect(x:min(down.x,point.x),y:min(down.y,point.y),width:abs(down.x-point.x),height:abs(down.y-point.y)))
        } else {
            if let last=path.last,hypot(last.x-point.x,last.y-point.y)>=3 { path.append(point) }
            trace.addLines(between:path); trace.closeSubpath()
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        outline.path=trace
        CATransaction.commit()
    }
    override func mouseUp(with event:NSEvent) {
        defer { path=[]; outline.path=nil; window?.invalidateCursorRects(for:self) }
        guard event.clickCount==1,let m=model,let data,!path.isEmpty else { return }
        if !drawn {
            let world=original.world(down,data.map,bounds.size)
            guard let xy=try? original.positions(data.map) else {return}
            let i=glass_pick(xy.pointer,data.map.cells,world.x,world.y,10/original.scale(data.map,bounds.size),
                             data.color.values.pointer,Int32(data.focus),data.mask?.pointer)
            if genes {
                if i>=0,m.features.indices.contains(Int(i)) { m.show(m.features[Int(i)]) }
            } else if i>=0 { m.inspect(Int(i)) } else { m.clearSelection() }
            return
        }
        if mode == .pan { return }
        let points=path.map{original.world($0,data.map,bounds.size)}
        guard let first=points.first else { return }
        var box=GlassBounds(x0:first.x,y0:first.y,x1:first.x,y1:first.y)
        for v in points { box.x0=min(box.x0,v.x); box.y0=min(box.y0,v.y); box.x1=max(box.x1,v.x); box.y1=max(box.y1,v.y) }
        m.select(mode == .lasso ? points:[],box,scene:data)
    }
    override func magnify(with event:NSEvent) { magnify(by:max(0.1,1+Float(event.magnification)),at:location(event)) }
    override func scrollWheel(with event:NSEvent) {
        let d=Float(event.scrollingDeltaY)*(event.hasPreciseScrollingDeltas ? 0.007:0.10)
        magnify(by:exp(max(-0.5,min(0.5,d))),at:location(event))
    }
    private func magnify(by factor:Float,at point:CGPoint) {
        guard let viewport,let data else { return }
        var camera=viewport.camera
        camera.magnify(factor,at:point,data.map,bounds.size)
        handleGesture(camera,viewport)
    }
    // Submit the gesture directly to Metal. SwiftUI updates text and any
    // linked view on its next run-loop pass. Coalesce high-rate input so the
    // command queue cannot grow with trackpad sampling frequency.
    private func handleGesture(_ camera:Camera,_ viewport:Viewport) {
        viewport.change(camera)
        guard let data,model?.comparison==nil,window?.occlusionState.contains(.visible)==true else {return}
        let t=CACurrentMediaTime()
        let hz=Double(max(60,window?.screen?.maximumFramesPerSecond ?? 60))
        guard t-lastGestureFrame>=0.85/hz else {return}
        lastGestureFrame=t
        self.data=SceneData(map:data.map,color:data.color,mask:data.mask,focus:data.focus,style:data.style,camera:camera)
        draw()
    }
    override func keyDown(with event:NSEvent) {
        switch event.keyCode {
        case 53:model?.escape()
        case 49:viewport?.fit()
        default:super.keyDown(with:event)
        }
    }
}

struct PointCanvas: NSViewRepresentable {
    let gpu: GPU
    let model: Explorer
    let scene: SceneData
    let moving: Bool
    var genes=false
    func makeNSView(context:Context) -> PointView {
        let v=PointView(gpu:gpu)
        v.model=model
        return v
    }
    func updateNSView(_ view: PointView, context: Context) {
        view.genes=genes
        view.display(scene,moving:moving)
        view.window?.invalidateCursorRects(for:view)
    }
}

struct MapPane: View {
    @ObservedObject var model: Explorer
    @ObservedObject var viewport: Viewport
    let color: Coloring
    let pinned: Bool
    var body: some View {
        if let scene=model.scene(color),let gpu=model.gpu {
            GeometryReader { geometry in
                ZStack {
                    PointCanvas(gpu:gpu,model:model,scene:scene,moving:viewport.moving)
                    if let axes=scene.map.scatter {
                        ScatterLabels(scene:scene,axes:axes).allowsHitTesting(false)
                    }
                    if scene.style.labels && color.isCategorical {
                        labels(scene,geometry.size).allowsHitTesting(false)
                    }
                    if let hit=model.probe,hit.index<scene.map.cells {
                        let i=hit.index
                        let xy=scene.camera.project([scene.map.xy[i*2],scene.map.xy[i*2+1]],z:scene.map.depth?.values[i] ?? 0,for:scene.map)
                        let position=scene.camera.screen(xy,scene.map,geometry.size)
                        if position.x.isFinite && position.y.isFinite && CGRect(origin:.zero,size:geometry.size).contains(position) {
                            Circle().strokeBorder(.white,lineWidth:1.5)
                                .shadow(color:.black,radius:2).frame(width:15,height:15).position(position).allowsHitTesting(false)
                            VStack(alignment:.leading,spacing:3) {
                                Text(hit.name ?? "Cell \((i+1).formatted())").font(.system(size:10,weight:.regular,design:.monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                Text(color.description(at:i)).font(.system(size:12,weight:.medium)).lineLimit(2)
                                if let pair=scene.map.scatter {
                                    ForEach([0,1],id:\.self) {axis in
                                        let key=axis==0 ? pair.x:pair.y
                                        Text(key.title+"   "+key.raw[i].formatted(.number.precision(.significantDigits(1...5)))).font(.caption).lineLimit(1)
                                    }
                                }
                                if !color.isCategorical,let group=model.grouping {
                                    Text(group.description(at:i)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            .padding(10).frame(width:min(195,geometry.size.width-12),alignment:.leading)
                            .background(Ink.panel.opacity(0.96),in:RoundedRectangle(cornerRadius:9))
                            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(.white.opacity(0.15)))
                            .position(popoverPoint(position,in:geometry.size))
                            .allowsHitTesting(false)
                        }
                    }
                }
                .clipped()
                .overlay(alignment:.bottomLeading) {
                    if let depth=scene.map.depth,geometry.size.width>282 && geometry.size.height>174 {
                        AxisCompass(camera:scene.camera,map:scene.map,depth:depth)
                    }
                }
                .overlay(alignment:.topLeading) {
                    if model.comparison != nil || model.showLinks {
                        HStack(spacing:5) {
                            if pinned { Image(systemName:"pin.fill") }
                            Text(model.showLinks ? "Cells · "+color.title : color.title)
                        }.font(.system(size:11,weight:.medium)).lineLimit(1)
                            .padding(.horizontal,9).padding(.vertical,6).background(.thinMaterial,in:Capsule()).padding(12)
                    }
                }
            }
        }
    }
    private func popoverPoint(_ p:CGPoint,in size:CGSize)->CGPoint {
        let y=min(max(p.y,56),size.height-56)
        if p.x+220<size.width { return CGPoint(x:p.x+113,y:y) }
        if p.x>=220 { return CGPoint(x:p.x-113,y:y) }
        let x=size.width<214 ? size.width/2:min(max(p.x,107),size.width-107)
        return CGPoint(x:x,y:p.y<size.height/2 ? p.y+62:p.y-62)
    }
    func labels(_ scene:SceneData,_ size:CGSize) -> some View {
        Canvas { context,_ in
            var occupied=[CGRect]()
            for g in color.largest.prefix(36) where scene.focus<0 || scene.focus==g.id {
                let xy=scene.camera.project(g.center,z:g.z,for:scene.map)
                let pos=scene.camera.screen(xy,scene.map,size)
                let text=Text(g.name).font(.system(size:11,weight:.semibold)).foregroundColor(.white)
                let resolved=context.resolve(text)
                let measure=resolved.measure(in:CGSize(width:164,height:48))
                let rect=CGRect(x:pos.x-measure.width/2-6,y:pos.y-measure.height/2-3,width:measure.width+12,height:measure.height+6)
                if !CGRect(origin:.zero,size:size).contains(rect) || occupied.contains(where:{$0.intersects(rect)}) { continue }
                occupied.append(rect.insetBy(dx:-3,dy:-3))
                context.fill(Path(roundedRect:rect,cornerRadius:5),with:.color(Color(Palette.dark).opacity(0.82)))
                context.draw(resolved,in:rect.insetBy(dx:6,dy:3))
            }
        }
    }
}
