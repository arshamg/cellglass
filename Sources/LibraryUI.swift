import AppKit
import SwiftUI

enum Ink {
    static let rail=Color(Palette.rgb(0x181F2D))
    static let panel=Color(Palette.rgb(0x171F2C))
    static let toolbar=Color(Palette.rgb(0x1B2433))
    static let edge=Color.white.opacity(0.09)
    static let accent=Color(Palette.rgb(0x96B7FF))
    static let text=Color(Palette.rgb(0xEFF3FA))
    static let sub=Color(Palette.rgb(0xA3B0C5))
    static let aqua=Color(Palette.rgb(0x61DCC7))
}
struct Hairline: View {
    var vertical=false
    var body:some View { Rectangle().fill(Ink.edge).frame(width:vertical ? 1:nil,height:vertical ? nil:1) }
}
struct MicroTitle: View {
    let label:String
    init(_ label:String) { self.label=label }
    var body:some View { Text(label.uppercased()).font(.system(size:10,weight:.semibold)).tracking(1.05).foregroundStyle(Ink.sub) }
}
struct IconAction:View {
    let name:String,tip:String
    var on=false
    var size:CGFloat=28
    let action:()->Void
    @State private var hover=false
    var body: some View {
        Button(action:action) {
            Image(systemName:name)
                .font(.system(size:13,weight:.medium))
                .foregroundStyle(on ? Ink.accent:Ink.text)
                .frame(width:size,height:size)
                .background(RoundedRectangle(cornerRadius:6).fill(on ? Ink.accent.opacity(0.15):Color.white.opacity(hover ? 0.09:0)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(tip).accessibilityLabel(tip).onHover{hover=$0}
    }
}
struct RailItem: View {
    let icon:String
    let tint:Color
    let label:String
    var detail:String?
    var selected=false
    var suffix:String?
    var action:()->Void
    @State private var hover=false
    var body:some View {
        Button(action:action) {
            HStack(spacing:10) {
                Image(systemName:icon).font(.system(size:14,weight:.medium)).foregroundStyle(tint).frame(width:18)
                VStack(alignment:.leading,spacing:2) {
                    Text(label).font(.system(size:12.5,weight:selected ? .semibold:.regular)).lineLimit(1).truncationMode(.middle)
                    if let detail { Text(detail).font(.system(size:11)).foregroundStyle(Ink.sub).lineLimit(1) }
                }
                Spacer(minLength:0)
                if let suffix { Text(suffix).monospacedDigit().font(.system(size:11)).foregroundStyle(Ink.sub) }
            }.padding(.horizontal,9).frame(height:detail==nil ? 32:48)
                .background(RoundedRectangle(cornerRadius:7).fill(selected ? Ink.accent.opacity(0.16):.white.opacity(hover ? 0.06:0)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover{hover=$0}
    }
}

struct Sidebar: View {
    @ObservedObject var model: Explorer
    @ObservedObject var downloads: Downloads
    private var local: [Entry] { Library.entries.filter{downloads.saved.contains($0.id) || downloads.previews.contains($0.id)} }
    private var recents: [URL] { model.recents.filter{Library.record($0)==nil} }
    var body:some View {
        VStack(spacing:0) {
            ScrollView {
                VStack(alignment:.leading,spacing:2) {
                    MicroTitle("Library").padding(.horizontal,9).padding(.bottom,5)
                    RailItem(icon:"heart.fill",tint:Collection.heart.tint,label:"Adult human heart",detail:"486,134 cells · Preview",selected:model.isExample) { model.open(Library.example) }
                        .contextMenu { Button("Open in New Window") {model.newWindow?(Library.example)} }
                    ForEach(local) { item in
                        let full=downloads.saved.contains(item.id)
                        let url=full ? item.destination:item.previewURL
                        RailItem(icon:item.source.icon,tint:item.source.tint,label:item.name=="All cells" ? item.series:item.name,
                                 detail:item.cells.formatted()+(full ? " cells":" cells · Map"),selected:url.path==model.current?.url.path) {
                            model.open(url)
                        }.contextMenu {
                            Button("Open in New Window") {model.newWindow?(url)}
                            if !full { Button("Get full atlas…") { model.library(item.source) } }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            Link("Dataset source",destination:item.page)
                        }.help(item.fullTitle)
                    }
                    RailItem(icon:"folder",tint:Ink.accent,label:"Open file or folder…") { model.openPanel() }
                    section("Collections")
                    ForEach(Collection.allCases) { kind in
                        RailItem(icon:kind.icon,tint:kind.tint,label:kind == .lung ? "Lung Cell Atlas":kind.rawValue,
                                 suffix:String(Library.entries.filter{$0.source==kind}.count)) { model.library(kind) }
                    }
                    RailItem(icon:"square.grid.2x2",tint:Ink.accent,label:"Browse all datasets") { model.library() }
                    if !recents.isEmpty {
                        section("Recents")
                        ForEach(recents,id:\.path) { item in
                            RailItem(icon:"doc",tint:Ink.sub,label:Library.title(item),selected:model.current?.url.path==item.path) { model.open(item) }
                                .help(item.path)
                                .contextMenu {
                                    Button("Open in New Window") {model.newWindow?(item)}
                                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item]) }
                                    Button("Remove from Recents") {
                                        model.recents.removeAll{$0.path==item.path}
                                        UserDefaults.standard.set(model.recents.map(\.path),forKey:"recentAtlases")
                                    }
                                }
                        }
                    }
                }.padding(.horizontal,10).padding(.vertical,18)
            }
            if let entry=downloads.active {
                Button { model.library(entry.source) } label: {
                    VStack(alignment:.leading,spacing:5) {
                        HStack { Text(entry.name).lineLimit(1); Spacer(); Text(downloads.fraction,format:.percent.precision(.fractionLength(0))) }
                        ProgressView(value:downloads.fraction)
                    }.font(.caption).padding(14)
                }.buttonStyle(.plain)
            } else if let error=downloads.error {
                Button {model.library()} label:{
                    Label("Download interrupted",systemImage:"exclamationmark.triangle")
                        .foregroundStyle(.orange).padding(12)
                }.buttonStyle(.plain).help(error)
            }
            Hairline()
            HStack {
                Button { model.sheet = .help } label: { Label("Shortcuts",systemImage:"keyboard") }.buttonStyle(.plain)
                Spacer()
                IconAction(name:"info.circle",tip:"Dataset details",size:24) { model.sheet = .about }
            }.font(.system(size:12)).foregroundStyle(Ink.sub).padding(.horizontal,15).frame(height:39)
        }.frame(width:222).background(Ink.rail)
    }
    func section(_ title:String) -> some View {
        MicroTitle(title).padding(.leading,9).padding(.top,22).padding(.bottom,6)
    }
}

struct CatalogView:View {
    @ObservedObject var model: Explorer
    @ObservedObject var downloads: Downloads
    @State private var query=""
    @State private var large:Entry?
    @State private var order=0
    var results:[Entry] {
        var r=Library.entries.filter{item in
            (model.filterCollection==nil || item.source==model.filterCollection) &&
            (query.isEmpty || (item.series+" "+item.name).localizedCaseInsensitiveContains(query))
        }
        if order==1 { r.sort{$0.bytes<$1.bytes} }
        if order==2 { r.sort{$0.cells>$1.cells} }
        return r
    }
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            HStack {
                VStack(alignment:.leading,spacing:5) {
                    Text("Explore collections").font(.system(size:23,weight:.semibold,design:.rounded))
                    Text("Open a lightweight map or download the full H5AD with gene values from CZ CELLxGENE.").font(.system(size:12)).foregroundStyle(Ink.sub)
                }
                Spacer()
                Button("Done") { model.sheet=nil }.keyboardShortcut(.cancelAction)
            }.padding(22)
            HStack {
                Picker("Collection",selection:$model.filterCollection) {
                    Text("All collections").tag(Collection?.none)
                    ForEach(Collection.allCases){Text($0.rawValue).tag(Optional($0))}
                }.labelsHidden().frame(width:185)
                TextField("Find a tissue or atlas",text:$query)
                Picker("Sort",selection:$order) {
                    Text("Featured").tag(0); Text("Smallest first").tag(1); Text("Most cells").tag(2)
                }.labelsHidden().frame(width:117)
            }.padding(.horizontal,22).padding(.bottom,15)
            if let kind=model.filterCollection {
                HStack {
                    Image(systemName:kind.icon).foregroundStyle(kind.tint)
                    Text(kind.subtitle)
                    Spacer()
                    if let item=Library.entries.first(where:{$0.source==kind}) { Link("Source ↗",destination:item.page) }
                }.foregroundStyle(Ink.sub).font(.system(size:11)).padding(.horizontal,24).padding(.bottom,12)
            }
            Hairline()
            ScrollView {
                LazyVStack(spacing:0) {
                    if results.isEmpty { Text("No matches. Try another tissue or collection.").foregroundStyle(Ink.sub).padding(.vertical,70) }
                    ForEach(results) { item in
                        row(item)
                        Hairline()
                    }
                }.padding(.horizontal,22)
            }.background(Color(Palette.dark))
            Hairline()
            if let message=downloads.error {
                HStack {
                    Text(message).font(.caption).foregroundStyle(.orange)
                    Spacer()
                    IconAction(name:"xmark",tip:"Dismiss") { downloads.error=nil }
                }.padding(.horizontal,22).padding(.vertical,8)
            }
            if let current=downloads.active {
                HStack(spacing:14) {
                    VStack(alignment:.leading,spacing:5) {
                        Text((downloads.previewing ? "Loading map · ":"Downloading · ")+current.fullTitle).font(.caption).lineLimit(1)
                        ProgressView(value:downloads.fraction)
                    }
                    Text(downloads.fraction,format:.percent.precision(.fractionLength(1))).monospacedDigit()
                    Button(downloads.previewing ? "Cancel":"Pause") { downloads.cancel() }
                }.padding(16)
            } else {
                HStack {
                    Text("\(results.count) datasets").monospacedDigit()
                    Spacer()
                    Text("Saved on this Mac for offline use")
                    if !downloads.saved.isEmpty || !downloads.previews.isEmpty { Button("Show in Finder") { NSWorkspace.shared.open(Library.directory) }.buttonStyle(.link) }
                }.font(.system(size:11)).foregroundStyle(Ink.sub).padding(16)
            }
        }
        .frame(width:810,height:553)
        .background(Ink.rail)
        .alert("Download this atlas?",isPresented:Binding(get:{large != nil},set:{if !$0 {large=nil}}),presenting:large) { item in
            Button("Download \(item.size)") { download(item) }
            Button("Cancel",role:.cancel) {}
        } message: { item in Text("\(item.fullTitle) requires \(item.size) of space. It will be saved in the Cellglass library on this Mac.") }
    }
    func download(_ item:Entry,map:Bool=false) {
        let open: (URL)->Void = { [weak model] u in
            guard let model else {return}
            if model.sheet == .library { model.open(u) }
            else { model.notice("Download complete. Open \(item.name) in Library.") }
        }
        if map { downloads.preview(item,whenReady:open) }
        else { downloads.start(item,whenReady:open) }
    }
    func row(_ item:Entry) -> some View {
        HStack(spacing:13) {
            Image(systemName:item.source.icon).foregroundStyle(item.source.tint).font(.system(size:16))
                .frame(width:34,height:34).background(item.source.tint.opacity(0.1),in:RoundedRectangle(cornerRadius:9))
            VStack(alignment:.leading,spacing:3) {
                Text(item.name).font(.system(size:13,weight:.medium)).lineLimit(2)
                Link(item.series,destination:item.page).font(.system(size:11)).foregroundStyle(Ink.sub)
            }
            Spacer(minLength:4)
            Text("\(item.cells.formatted()) cells").frame(width:113,alignment:.trailing)
            if let plan=item.preview {
                let saved=downloads.previews.contains(item.id)
                Button { download(item,map:true) } label: {
                    Text(saved ? "Open map":"Map · "+plan.size).frame(width:102)
                }.disabled(downloads.active != nil && !saved)
                    .help("View all positions and selected annotations · "+plan.size)
            }
            Text(item.size).frame(width:66,alignment:.trailing).foregroundStyle(Ink.sub)
            if downloads.saved.contains(item.id) {
                Button("Open full file") { model.open(item.destination) }.frame(width:103)
            } else if downloads.partials.contains(item.id) {
                HStack(spacing:3) {
                    Button("Resume") {download(item)}
                    Menu {
                        Button("Show in Finder") {NSWorkspace.shared.activateFileViewerSelecting([item.partial])}
                        Button("Discard Partial Download",role:.destructive) {downloads.discard(item)}
                    } label: {Image(systemName:"ellipsis.circle")}.menuStyle(.borderlessButton).fixedSize()
                }.frame(width:103).disabled(downloads.active != nil)
                .help(ByteCountFormatter.string(fromByteCount:item.retained,countStyle:.file)+" downloaded")
            } else {
                Button { if item.bytes>=1_000_000_000 { large=item } else { download(item) } }
                    label: { Label("Download",systemImage:"arrow.down.circle") }
                    .frame(width:103).disabled(downloads.active != nil)
            }
        }.font(.system(size:12)).monospacedDigit().padding(.vertical,12)
    }
}
