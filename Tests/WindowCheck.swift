import AppKit

@MainActor enum WindowCheck {
    static func until(_ test:()->Bool) async {
        for _ in 0..<300 {
            if test() {return}
            try? await Task.sleep(for:.milliseconds(20))
        }
        print("FAILED waiting for window state")
        exit(1)
    }
    static func run(_ windows:()->[(window:NSWindow,model:Explorer)]) async {
        await until({windows().count==1 && windows()[0].model.features.count==24})
        let first=windows()[0].model
        let original=first.map!.id
        first.show(first.features[3])
        await until({first.color?.gene==3})
        let scene=first.scene(first.color!)!
        first.select([],scene.map.bounds,scene:scene)
        await until({first.selectionCount>0})
        let selected=first.selectionCount
        let url=URL(fileURLWithPath:".work/fixtures/linked-v3.zarr")
        first.newWindow?(url)
        await until({windows().count==2 && windows().contains(where:{$0.model.features.count==256})})
        let second=windows().first(where:{$0.model !== first})!
        precondition(second.model.selectionCount==0 && second.model.current?.url==url)
        precondition(second.model.gpu===first.gpu)
        second.model.show(second.model.features[8])
        first.show(first.features[6])
        await until({first.color?.gene==6 && second.model.color?.gene==8})
        precondition(first.selectionCount==selected && first.map?.id==original)
        second.window.close()
        await until({windows().count==1})
        first.show(first.features[7])
        await until({first.color?.gene==7})
        precondition(first.map?.id==original && first.selectionCount==selected)
        print("PASS two documents, independent masks, shared GPU, window close and subsequent read")
        fflush(stdout)
        NSApp.terminate(nil)
    }
}
