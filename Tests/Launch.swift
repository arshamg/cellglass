import MetalKit
import AppKit

// Test executable only. Nothing is read back from the GPU.
enum LaunchClock {
    static var started=0.0,opened=0.0
    static var listening=false
    static var drags = Int(ProcessInfo.processInfo.environment["DRAGS"] ?? "") ?? 0
    static var moved=0.0, released=0.0, before:Float=0
    static var trials=[[String:Any]]()
    static let queue = ProcessInfo.processInfo.environment["QUEUE_DRAGS"]=="1"
    static var dispatched=0.0
    static var monitor:Any?
    static func send(_ view:PointView) {
        guard let window=view.window,let data=view.data else {exit(3)}
        let pt=view.convert(.init(x:view.bounds.midX,y:view.bounds.midY),to:nil)
        let delta:CGFloat=trials.count%2==0 ? 40:-40
        func make(_ type:NSEvent.EventType,_ dx:CGFloat)->NSEvent {
            NSEvent.mouseEvent(with:type,location:.init(x:pt.x+dx,y:pt.y),modifierFlags:[],timestamp:CACurrentMediaTime(),windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        }
        before=data.camera.offset.x
        if queue {
            // Send events only to the test process. Include AppKit queueing
            // and hit testing, without changing the physical cursor.
            if monitor==nil {
                monitor=NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDragged,.leftMouseUp]) { e in
                    if e.windowNumber==window.windowNumber {
                        if e.type == .leftMouseDragged {dispatched=CACurrentMediaTime()}
                        else {released=CACurrentMediaTime()}
                    }
                    return e
                }
            }
            let start=make(.leftMouseDown,0),move=make(.leftMouseDragged,delta),up=make(.leftMouseUp,delta)
            dispatched=0;released=0
            NSApp.postEvent(start,atStart:false)
            moved=CACurrentMediaTime()
            NSApp.postEvent(move,atStart:false)
            NSApp.postEvent(up,atStart:false)
            return
        }
        view.mouseDown(with:make(.leftMouseDown,0))
        let move=make(.leftMouseDragged,delta),up=make(.leftMouseUp,delta)
        moved=CACurrentMediaTime()
        dispatched=moved
        view.mouseDragged(with:move)
        released=CACurrentMediaTime()
        view.mouseUp(with:up)
    }
    static func finish(_ values:[String:Any]) {
        guard let data=try? JSONSerialization.data(withJSONObject:values) else {exit(2)}
        print(String(decoding:data,as:UTF8.self));fflush(stdout)
        NSApplication.shared.terminate(nil)
    }
    final class Timing {
        var command:MTLCommandBuffer?
    }
    static func watch(_ drawable:CAMetalDrawable,view:PointView,scene:SceneData) -> Timing? {
        let count=scene.map.cells
        if drags>0 {
            let first = !listening
            let after=scene.camera.offset.x
            guard first || (moved>0 && after != before) else {return nil}
            let stamp=Timing()
            listening=true
            let start=moved
            moved=0
            let submitted=CACurrentMediaTime()
            drawable.addPresentedHandler { surface in
                let t=surface.presentedTime
                DispatchQueue.main.async {
                    if !first {
                        guard t>released && (after-before)*(trials.count%2==0 ? 1:-1)<0 else {
                            fputs("No presentation or wrong shift, time \(t), released \(released), before \(before), after \(after)\n",stderr)
                            exit(4)
                        }
                        guard let command=stamp.command,command.gpuEndTime>start else {exit(5)}
                        guard dispatched>=start && released>=dispatched && submitted>=dispatched else {exit(6)}
                        trials.append(["queue_ms":(dispatched-start)*1000,"before":before,"after":after,"n":count,
                            "gpu_done_ms":(command.gpuEndTime-start)*1000,
                            "drag_ms":(t-start)*1000,"release_ms":(t-released)*1000,"submit_ms":(submitted-start)*1000])
                    }
                    if trials.count==drags {
                        finish(["plot_width":view.bounds.width,"plot_height":view.bounds.height,"trials":trials])
                    } else {
                        // Vary idle time to avoid locking to one refresh phase.
                        let ms=285+((trials.count*37)%71)
                        DispatchQueue.main.asyncAfter(deadline:.now()+Double(ms)*0.001) {send(view)}
                    }
                }
            }
            return stamp
        }
        guard !listening else {return nil}
        listening=true
        let w=drawable.texture.width,h=drawable.texture.height
        let submitted=CACurrentMediaTime()
        drawable.addPresentedHandler { surface in
            let t=surface.presentedTime
            DispatchQueue.main.async {
                var usage=rusage();getrusage(RUSAGE_SELF,&usage)
                let values:[String:Any]=["n":count,"width":w,"height":h,
                    "main_ms":(t-started)*1000,"open_ms":(t-opened)*1000,
                    "to_draw_ms":(submitted-opened)*1000,"rss_bytes":usage.ru_maxrss]
                guard t>opened else {exit(2)}
                finish(values)
            }
        }
        return nil
    }
}
