import SwiftUI

struct Heatmap: View {
    @ObservedObject var model:Explorer
    let group:Coloring
    @State private var hover:String?
    var body:some View {
        let top=Array(group.largest.prefix(60))
        return VStack(alignment:.leading,spacing:6) {
            HStack(spacing:8) {
                MicroTitle("Mean by \(group.title)")
                if group.largest.count>60 { Text("60 largest groups").font(.caption) }
                Spacer()
                Text(hover ?? (model.dotPlot ? "Size shows % nonzero":"Color scaled per gene")).font(.system(size:11)).foregroundStyle(Ink.sub).lineLimit(1)
                if model.selection != nil {
                    Button(model.heatSelected ? "Selected":"All cells") {model.summarize(selectedOnly:!model.heatSelected)}
                        .controlSize(.small).help("Switch between selected cells and the full atlas")
                }
                IconAction(name:model.dotPlot ? "square.grid.3x3.fill":"circle.grid.3x3.fill",tip:model.dotPlot ? "Show heatmap":"Show dot plot",size:22){model.dotPlot.toggle()}
                IconAction(name:"square.and.arrow.up",tip:"Export all groups as CSV",size:22){model.exportSummary()}
                IconAction(name:"xmark",tip:"Close heatmap",size:22){model.showHeat=false}
            }
            ScrollView([.horizontal,.vertical]) {
                VStack(alignment:.leading,spacing:3) {
                    HStack(spacing:3) {
                        Text("").frame(width:78)
                        ForEach(top) { g in
                            Button { model.restoreGroups();model.toggleFocus(g.id) } label:{
                                Circle().fill(Color(Palette.group(g.id,light:model.style.light))).frame(width:9,height:9).frame(width:19,height:16)
                            }.buttonStyle(.plain).help(g.name)
                                .onHover { hover=$0 ? g.name:nil }
                        }
                    }
                    ForEach(model.heat) { row in
                        HStack(spacing:3) {
                            Button { model.show(row.feature) } label:{
                                Text(row.feature.label).font(.system(size:11,weight:.medium)).lineLimit(1).frame(width:78,alignment:.leading)
                            }.buttonStyle(.plain)
                            ForEach(top) { g in
                                let mean=row.means[g.id]
                                let exists=row.counts[g.id]>0
                                let text=exists ? "\(g.name) · \(row.feature.label)  \(mean.formatted(.number.precision(.significantDigits(1...3))))  ·  \(row.fractions[g.id].formatted(.percent.precision(.fractionLength(1)))) nonzero":"\(g.name) · No finite observations"
                                Button { model.show(row.feature) } label: {
                                    let fill=(mean<0 ? Color(Palette.rgb(0xF7977A)):Ink.aqua).opacity(0.11+0.89*abs(mean)/row.span)
                                    ZStack {
                                        if !exists {
                                            Image(systemName:"minus").font(.system(size:8)).foregroundStyle(.tertiary)
                                        } else if model.dotPlot {
                                            let d=16*sqrt(row.fractions[g.id])
                                            Circle().fill(fill).frame(width:d,height:d)
                                        } else { RoundedRectangle(cornerRadius:2).fill(fill) }
                                    }.frame(width:19,height:17).contentShape(Rectangle())
                                }.buttonStyle(.plain).help(text).onHover {hover=$0 ? text:nil}
                            }
                        }
                    }
                }
            }.frame(height:min(154,CGFloat(model.heat.count*20+24)))
        }.padding(.horizontal,14).padding(.vertical,9).background(Ink.panel)
    }
}
struct HelpView:View {
    @ObservedObject var model:Explorer
    let rows=[("New window","⌘N"),("Open H5AD or Zarr","⌘O"),("Browse published atlases","⌘B"),("Library / inspector","⌘1 / ⌘2"),("Find a gene","⌘F"),("Link cells and genes","⌘G"),("Compare color views","⌘D"),("Zoom","Scroll or pinch"),("Fit the map","⌘0 or double-click"),("Rectangle selection","⇧ drag"),("Lasso selection","⌥ drag"),("Fit selection","⇧⌘0"),("Undo / redo selection","⌘Z / ⇧⌘Z"),("Inspect a cell","Click a point"),("Focus a group","Click its legend entry"),("Clear or cancel","Esc"),("Save active plot","⇧⌘S")]
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Text("Using Cellglass").font(.system(size:22,weight:.semibold,design:.rounded)).padding(.bottom,6)
            ForEach(rows,id:\.0){ pair in
                HStack { Text(pair.0); Spacer();Text(pair.1).font(.system(size:12,weight:.medium,design:.monospaced)).foregroundStyle(Ink.accent) }
            }
            Divider()
            Text("Choose a cell grouping, then pin genes to compare their mean values in a heatmap. Click a heatmap row to show that gene on the map.")
                .font(.system(size:12)).foregroundStyle(Ink.sub).fixedSize(horizontal:false,vertical:true)
            HStack { Spacer(); Button("Done") {model.sheet=nil}.keyboardShortcut(.defaultAction) }
        }.padding(24).frame(width:438).background(Ink.rail)
    }
}
struct DetailsView:View {
    @ObservedObject var model:Explorer
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            Text(model.title).font(.system(size:21,weight:.semibold,design:.rounded))
            if let info=model.current {
                Text("\(info.count.formatted()) cells · \(info.featureCount.formatted()) genes · \(info.maps.isEmpty ? "Custom scatter" : info.maps.map{displayMap($0.key)}.joined(separator:", "))")
                    .font(.callout).foregroundStyle(Ink.sub)
                if model.isExample {
                    Text("Heart Cell Atlas").font(.headline)
                    Text("This preview includes all 486,134 published cell and nucleus positions, 24 genes, two UMAP axes, three PCA axes, and selected annotations. Row numbers replace the original identifiers. Counts in the annotations refer to the original study.")
                    Text("Litviňuková et al., Cells of the adult human heart, Nature (2020). Distributed by CZ CELLxGENE Discover.").foregroundStyle(Ink.sub)
                    HStack {
                        Link("Study ↗",destination:URL(string:"https://doi.org/10.1038/s41586-020-2797-4")!)
                        Link("HCA source ↗",destination:URL(string:"https://explore.data.humancellatlas.org/projects/ad98d3cd-26fb-4ee3-99c9-8a2ab085e737")!)
                        Link("CC BY 4.0 ↗",destination:URL(string:"https://creativecommons.org/licenses/by/4.0/")!)
                    }
                    Button("Browse full heart datasets…") { model.library(.heart) }
                } else {
                    if let entry=Library.record(info.url) {
                        if model.mapPreview != nil {
                            Text("This cached map contains all published UMAP positions, selected annotations and sequential row numbers. Open the full file for gene values.")
                            Button("Get full file · "+entry.size) { model.library(entry.source) }
                        }
                        Link(entry.series+" on CZ CELLxGENE ↗",destination:entry.page)
                        Link(entry.doi,destination:URL(string:"https://doi.org/"+entry.doi)!)
                    }
                    Text(info.url.path).textSelection(.enabled).font(.system(size:11,design:.monospaced)).foregroundStyle(Ink.sub)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([info.url]) }
                }
            }
            if let plan=model.indexPlan {
                HStack {
                    Text(model.indexPresent ? "Local index · "+plan.size:"Speed up gene lookups").font(.callout)
                    Spacer()
                    Button(model.indexPresent ? "Remove index…":"Create index…") {
                        model.sheet=nil
                        DispatchQueue.main.async {model.confirmIndex()}
                    }.disabled(model.busy != nil)
                }
            }
            Divider()
            Text("Read-only viewer for saved coordinates and measurements. Values come from the selected layer without normalization. No cell data is uploaded.").font(.callout).foregroundStyle(Ink.sub)
            HStack {
                Text(model.gpu?.device.name ?? "Metal unavailable").font(.caption).foregroundStyle(Ink.sub)
                Spacer()
                Button("Done"){model.sheet=nil}.keyboardShortcut(.defaultAction)
            }
        }.fixedSize(horizontal:false,vertical:true).padding(24).frame(width:458).background(Ink.rail)
    }
}
