import AppKit
import SwiftUI

@main
enum Cellglass {
    @MainActor static func main() {
        #if LATENCY
        LaunchClock.started=CACurrentMediaTime()
        #endif
        // Overlap Metal pipeline compilation with AppKit startup.
        DispatchQueue.global(qos:.userInitiated).async { _=GPU.shared }
        let app=NSApplication.shared
        let delegate=AppDelegate()
        #if WINDOW_TEST
        app.setActivationPolicy(.accessory)
        #elseif LATENCY
        app.setActivationPolicy(LaunchClock.drags>0 ? .regular:.accessory)
        #else
        app.setActivationPolicy(.regular)
        #endif
        app.delegate=delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate:NSObject,NSApplicationDelegate,NSWindowDelegate {
    private var documents=[ObjectIdentifier:(window:NSWindow,model:Explorer)]()
    private var pending=[URL]()
    private var launched=false
    private let downloads=Downloads()
    private var commands=[(Explorer)->Void]()
    private var active:Explorer? {
        guard let w=NSApp.mainWindow ?? NSApp.keyWindow else {return documents.values.first?.model}
        return documents[ObjectIdentifier(w)]?.model
    }

    func application(_ application:NSApplication,open urls:[URL]) {
        guard launched else {pending.append(contentsOf:urls);return}
        for url in urls {openWindow(url)}
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        launched=true
        buildMenus()
        let arguments=CommandLine.arguments.dropFirst().compactMap { arg -> URL? in
            let u=URL(fileURLWithPath:arg)
            return ["h5ad","zarr"].contains(u.pathExtension.lowercased()) ? u:nil
        }
        let files=pending.isEmpty ? arguments:pending
        for url in files.isEmpty ? [Library.example]:files {openWindow(url)}
        pending=[]
        #if WINDOW_TEST
        Task { @MainActor in await WindowCheck.run { Array(self.documents.values) } }
        #endif
    }
    func openWindow(_ url:URL) {
        let model=Explorer(downloads:downloads)
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:1400,height:860),
                       styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],
                       backing:.buffered,defer:false)
        let prior=NSApp.mainWindow
        documents[ObjectIdentifier(w)]=(w,model)
        model.newWindow={ [weak self] url in self?.openWindow(url) }
        model.didOpen={ [weak w] url in
            w?.representedURL=url
            w?.title=Library.title(url)+" — Cellglass"
        }
        w.title="Cellglass"
        w.titleVisibility = .hidden; w.titlebarAppearsTransparent=true
        w.titlebarSeparatorStyle = .none
        w.isReleasedWhenClosed=false; w.delegate=self
        w.appearance=NSAppearance(named:.darkAqua)
        w.backgroundColor=NSColor(Color(Palette.dark))
        w.contentView=NSHostingView(rootView:Workspace(model:model))
        w.contentMinSize=NSSize(width:660,height:550)
        let visible=NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1440,height:900)
        w.setContentSize(NSSize(width:max(960,min(1480,visible.width-66)),height:max(590,min(940,visible.height-60))))
        w.center()
        #if LATENCY || WINDOW_TEST
        w.setContentSize(NSSize(width:1360,height:830))
        #else
        if documents.count==1 {w.setFrameAutosaveName("Cellglass Workspace")}
        else if let prior {
            w.setFrame(prior.frame,display:false)
            w.cascadeTopLeft(from:NSPoint(x:prior.frame.minX+26,y:prior.frame.maxY-26))
        }
        #endif
        #if WINDOW_TEST
        w.orderFront(nil)
        #elseif LATENCY
        if LaunchClock.drags>0 {w.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)}
        else {w.orderFront(nil)}
        #else
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        #endif
        #if LATENCY
        LaunchClock.opened=CACurrentMediaTime()
        #endif
        if model.gpu != nil { model.open(url) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool { true }
    func windowWillClose(_ notification:Notification) {
        guard let w=notification.object as? NSWindow else {return}
        documents.removeValue(forKey:ObjectIdentifier(w))?.model.dispose()
    }
    func windowDidBecomeMain(_ notification:Notification) {
        guard documents.count>1,let w=notification.object as? NSWindow else {return}
        documents[ObjectIdentifier(w)]?.model.refreshRecents()
    }
    func applicationWillTerminate(_ notification:Notification) {
        downloads.cancel()
        for doc in documents.values {doc.model.dispose()}
    }
    private func buildMenus() {
        let bar=NSMenu()
        func menu(_ name:String)->NSMenu {
            let item=NSMenuItem()
            let child=NSMenu(title:name); item.submenu=child; bar.addItem(item); return child
        }
        func command(_ m:NSMenu,_ name:String,_ key:String="",_ mods:NSEvent.ModifierFlags = .command,_ action:@escaping (Explorer)->Void) {
            let i=NSMenuItem(title:name,action:#selector(invoke(_:)),keyEquivalent:key)
            i.tag=commands.count; commands.append(action)
            i.target=self; i.keyEquivalentModifierMask=mods
            m.addItem(i)
        }
        let app=menu("Cellglass")
        app.addItem(withTitle:"About Cellglass",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        app.addItem(.separator())
        app.addItem(withTitle:"Hide Cellglass",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        app.addItem(withTitle:"Hide Others",action:#selector(NSApplication.hideOtherApplications(_:)),keyEquivalent:"h").keyEquivalentModifierMask=[.command,.option]
        app.addItem(withTitle:"Show All",action:#selector(NSApplication.unhideAllApplications(_:)),keyEquivalent:"")
        app.addItem(.separator())
        app.addItem(withTitle:"Quit Cellglass",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let file=menu("File")
        command(file,"New Window","n") { model in model.newWindow?(model.current?.url ?? Library.example) }
        command(file,"Open Atlas…","o") { model in model.openPanel() }
        command(file,"Browse Collections…","b") { model in model.library() }
        command(file,"Open Heart Preview") { model in model.open(Library.example) }
        command(file,"Dataset Details","i") { model in model.sheet = .about }
        file.addItem(.separator())
        command(file,"Save Active Plot…","s",[.command,.shift]) { model in model.savePlot() }
        command(file,"Export Selected Cells…","e",[.command,.shift]) { model in model.exportSelection() }
        file.addItem(.separator())
        file.addItem(withTitle:"Close",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        let edit=menu("Edit")
        for (name,key,action) in [("Cut","x",#selector(NSText.cut(_:))),("Copy","c",#selector(NSText.copy(_:))),
                                  ("Paste","v",#selector(NSText.paste(_:))),("Select All","a",#selector(NSText.selectAll(_:)))] {
            edit.addItem(withTitle:name,action:action,keyEquivalent:key)
        }
        edit.addItem(.separator())
        command(edit,"Undo Selection","z") { model in model.undoSelection() }
        command(edit,"Redo Selection","z",[.command,.shift]) { model in model.undoSelection(redo:true) }
        command(edit,"Invert Selection","i",[.command,.shift]) { model in model.invertSelection() }
        command(edit,"Find Gene","f") { model in model.showInspector=true; model.panel = .genes; NotificationCenter.default.post(name:.init("FocusGene"),object:model) }
        command(edit,"Clear Selection","k") { model in model.clearSelection(); model.focus=nil }
        let view=menu("View")
        command(view,"Toggle Library","1") { model in model.showSources.toggle() }
        command(view,"Toggle Inspector","2") { model in model.showInspector.toggle() }
        command(view,"Compare","d") { model in model.compare() }
        command(view,"Link Cells and Genes","g") { model in model.toggleLinks() }
        command(view,"Group Labels","l") { model in model.style.labels.toggle() }
        command(view,"Fit Selection","0",[.command,.shift]) { model in model.fitSelection() }
        command(view,"Fit Map","0") { model in model.viewport.fit() }
        command(view,"Zoom In","=") { model in model.viewport.zoom(1.3) }
        command(view,"Zoom Out","-") { model in model.viewport.zoom(1/1.3) }
        view.addItem(.separator())
        view.addItem(withTitle:"Enter Full Screen",action:#selector(NSWindow.toggleFullScreen(_:)),keyEquivalent:"f").keyEquivalentModifierMask=[.command,.control]
        let win=menu("Window")
        win.addItem(withTitle:"Minimize",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        win.addItem(withTitle:"Zoom",action:#selector(NSWindow.performZoom(_:)),keyEquivalent:"")
        NSApp.windowsMenu=win
        let help=menu("Help")
        command(help,"Cellglass Shortcuts","?",[.command,.shift]) { model in model.sheet = .help }
        command(help,"Third-party notices") { _ in NSWorkspace.shared.open(Library.resource("Notices","txt")) }
        NSApp.mainMenu=bar
    }
    @objc func invoke(_ sender:NSMenuItem) {
        guard commands.indices.contains(sender.tag),let model=active,model.sheet==nil else {return}
        commands[sender.tag](model)
    }
}
