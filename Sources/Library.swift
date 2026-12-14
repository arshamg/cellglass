import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Foundation

extension UTType {
    static let h5ad = UTType(importedAs: "org.scverse.h5ad",conformingTo:.data)
    static let zarr = UTType(importedAs: "org.scverse.zarr",conformingTo:.folder)
}

enum Collection: String, CaseIterable, Identifiable {
    case heart="Heart Cell Atlas", lung="Human Lung Cell Atlas", tabula="Tabula Sapiens", retina="Human Retina Atlas"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .heart: return "heart.fill"
        case .lung: return "lungs.fill"
        case .tabula: return "figure.stand"
        case .retina: return "eye.fill"
        }
    }
    var tint: Color {
        switch self {
        case .heart: return Color(Palette.rgb(0xFF918C))
        case .lung: return Color(Palette.rgb(0x51D5C3))
        case .tabula: return Color(Palette.rgb(0x94AFFF))
        case .retina: return Color(Palette.rgb(0xFCB579))
        }
    }
    var subtitle: String {
        switch self {
        case .heart: return "Litviňuková et al. · Nature, 2020"
        case .lung: return "Human Cell Atlas · Nature Medicine, 2023"
        case .tabula: return "Tabula Sapiens Consortium · Science, 2022"
        case .retina: return "Adult retina · Cell Genomics, 2023"
        }
    }
}

struct Entry: Codable, Identifiable, Hashable {
    let id: String
    let name, series: String
    let cells, features: Int
    let bytes: Int64
    let url, page: URL
    let doi: String
    var source: Collection { Collection(rawValue:series) ?? .tabula }
    var size: String { ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file) }
    var destination: URL { Library.directory.appendingPathComponent(url.lastPathComponent) }
    var fullTitle: String { series+" · "+name }
}

enum Library {
    static let directory = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        .appendingPathComponent("Cellglass/Atlases",isDirectory:true)
    static let example = resource("Heart","h5ad")
    static let entries = (try? JSONDecoder().decode([Entry].self,from:Data(contentsOf:resource("Catalog","json")))) ?? []
    static func resource(_ name:String,_ ext:String) -> URL {
        Bundle.main.url(forResource:name,withExtension:ext) ?? URL(fileURLWithPath:"Resources/\(name).\(ext)")
    }
    static func record(_ url: URL) -> Entry? {
        guard url.deletingLastPathComponent().path==directory.path else {return nil}
        let slug=url.deletingPathExtension().lastPathComponent
        return entries.first { $0.url.deletingPathExtension().lastPathComponent==slug }
    }
    static func title(_ url: URL) -> String {
        if url.path==example.path { return "Adult human heart" }
        return record(url)?.fullTitle ?? url.deletingPathExtension().lastPathComponent
    }
    static func hasFile(_ item: Entry) -> Bool {
        let size=(try? item.destination.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
        return size==item.bytes
    }
}

// No server, cookies or analytics. Explicit downloads only, published URLs
// only, temporary files validated before an atomic move into the library.
final class Downloads: NSObject,ObservableObject,@unchecked Sendable {
    @Published private(set) var active: Entry?
    @Published private(set) var fraction=0.0
    @Published private(set) var saved=Set<String>()
    @Published private(set) var previews=Set<String>()
    @Published private(set) var previewing=false
    private var previewJob:PreviewJob?
    private var previewGeneration=0
    @Published var error: String?
    @Published private(set) var partials=Set<String>()
    private var transfer:AtlasTransfer?
    private var callback: ((URL)->Void)?
    override init() { super.init(); refresh() }
    func refresh() {
        saved=Set(Library.entries.filter(Library.hasFile).map(\.id))
        previews=Set(Library.entries.filter(\.previewSaved).map(\.id))
        partials=Set(Library.entries.filter{$0.retained>0}.map(\.id))
    }
    func preview(_ item:Entry,whenReady:@escaping (URL)->Void) {
        if item.previewSaved { refresh();whenReady(item.previewURL);return }
        guard active==nil,let plan=item.preview else {return}
        previewing=true;active=item;fraction=0;callback=whenReady;error=nil
        previewGeneration+=1
        let stamp=previewGeneration
        let job=PreviewJob(item,plan,update:{ [weak self] value in
            if let self,self.previewGeneration==stamp,value>self.fraction+0.003 {self.fraction=value}
        },complete:{ [weak self] error in
            if let self,self.previewGeneration==stamp {self.finish(error)}
        })
        previewJob=job;job.start()
    }
    func start(_ item: Entry,whenReady: @escaping (URL)->Void) {
        if Library.hasFile(item) { refresh(); whenReady(item.destination); return }
        guard active==nil else { return }
        guard item.url.scheme=="https",item.url.host=="datasets.cellxgene.cziscience.com" else {
            error="The catalog source is invalid."; return
        }
        do {
            try FileManager.default.createDirectory(at:Library.directory,withIntermediateDirectories:true)
            guard let plan=item.preview else { throw GlassError("Missing file information.") }
            let capacity=availableSpace(at:Library.directory)
            let remaining=max(0,item.bytes-item.retained)
            if let capacity,capacity < remaining + 1_073_741_824 {
                let size=ByteCountFormatter.string(fromByteCount:remaining,countStyle:.file)
                throw GlassError("Free up at least \(size) plus 1 GB for this download.")
            }
            active=item; fraction=Double(item.retained)/Double(item.bytes); callback=whenReady; error=nil
            let job=AtlasTransfer(item,plan,update:{[weak self] value in
                if let self,value>self.fraction {self.fraction=value}
            },done:{[weak self] message,paused in
                if paused {self?.callback=nil}
                self?.finish(message)
            })
            transfer=job;job.start()
        } catch { self.error=error.localizedDescription }
    }
    func cancel() {
        if let transfer { callback=nil;transfer.pause();return }
        previewGeneration+=1;previewJob?.cancel();previewJob=nil;previewing=false
        callback=nil; active=nil; fraction=0
    }
    func discard(_ entry:Entry) {
        guard entry != active,partials.contains(entry.id) else {return}
        do {
            try FileManager.default.trashItem(at:entry.partial,resultingItemURL:nil)
            refresh()
        } catch {self.error=error.localizedDescription}
    }
    private func finish(_ message:String?) {
        let callback=self.callback, current=active, mapOnly=previewing
        previewGeneration+=1;previewJob=nil;previewing=false
        transfer=nil; self.callback=nil; active=nil; error=message
        refresh()
        if message==nil,let current { callback?(mapOnly ? current.previewURL:current.destination) }
    }
}
