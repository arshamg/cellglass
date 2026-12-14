import AppKit
import SwiftUI

/// An AppKit table provides row reuse, keyboard selection, native scrolling
/// and accessibility without creating one SwiftUI view per feature.
struct FeatureTable:NSViewRepresentable {
    @ObservedObject var model:Explorer
    func makeCoordinator()->Coordinator { Coordinator(model) }
    func makeNSView(context:Context)->NSScrollView {
        let table=NSTableView()
        table.headerView=nil;table.backgroundColor = .clear
        table.rowHeight=43;table.intercellSpacing=NSSize(width:0,height:1)
        table.style = .plain;table.usesAlternatingRowBackgroundColors=false
        table.allowsEmptySelection=true;table.allowsMultipleSelection=false
        table.selectionHighlightStyle = .regular
        table.setAccessibilityLabel("Genes")
        let column=NSTableColumn(identifier:NSUserInterfaceItemIdentifier("symbol"))
        column.minWidth=115;column.resizingMask=[.autoresizingMask]
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.delegate=context.coordinator;table.dataSource=context.coordinator
        let scroll=NSScrollView()
        scroll.hasVerticalScroller=true;scroll.hasHorizontalScroller=false
        scroll.drawsBackground=false;scroll.borderType = .noBorder
        scroll.autohidesScrollers=true;scroll.documentView=table
        table.sizeLastColumnToFit()
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context) {
        guard let table=scroll.documentView as? NSTableView else {return}
        context.coordinator.update(table)
    }

    final class Coordinator:NSObject,NSTableViewDataSource,NSTableViewDelegate {
        weak var model:Explorer?
        private var ids=[Int]()
        private var revision = -1
        private var current:Int?
        private var pins=Set<Int>()
        private var updating=false
        init(_ model:Explorer) {self.model=model}
        func update(_ table:NSTableView) {
            guard let model else {return}
            updating=true
            defer {updating=false}
            let newQuery=revision != model.resultsVersion
            let next=Set(model.pinned.map(\.id))
            if newQuery {
                ids=model.results;revision=model.resultsVersion;pins=next
                table.reloadData()
                if !ids.isEmpty {table.scrollRowToVisible(0)}
            } else if next != pins {
                pins=next
                let rows=table.rows(in:table.visibleRect)
                if rows.location != NSNotFound,rows.length>0 {
                    table.reloadData(forRowIndexes:IndexSet(integersIn:rows.location..<min(rows.location+rows.length,ids.count)),columnIndexes:[0])
                }
            }
            let selection=model.color?.gene
            if newQuery || selection != current {
                current=selection
                if let selection,let row=ids.firstIndex(of:selection) {
                    table.selectRowIndexes([row],byExtendingSelection:false)
                    if !newQuery { table.scrollRowToVisible(row) }
                } else {table.deselectAll(nil)}
            }
        }
        func numberOfRows(in tableView:NSTableView)->Int {ids.count}
        func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int)->NSView? {
            guard let model,ids.indices.contains(row),model.features.indices.contains(ids[row]) else {return nil}
            let f=model.features[ids[row]]
            let cell=tableView.makeView(withIdentifier:FeatureCell.reuse,owner:self) as? FeatureCell ?? FeatureCell()
            cell.show(f,pinned:pins.contains(f.id),target:self,action:#selector(pin(_:)))
            return cell
        }
        func tableViewSelectionDidChange(_ notification:Notification) {
            guard !updating,let table=notification.object as? NSTableView,let model,
                  ids.indices.contains(table.selectedRow),revision==model.resultsVersion else {return}
            let id=ids[table.selectedRow]
            guard model.features.indices.contains(id) else {return}
            model.show(model.features[id])
        }
        @objc private func pin(_ button:NSButton) {
            guard let model,model.features.indices.contains(button.tag),revision==model.resultsVersion else {return}
            model.pin(model.features[button.tag])
        }
    }
}

private final class FeatureCell:NSTableCellView {
    static let reuse=NSUserInterfaceItemIdentifier("feature")
    private let name=NSTextField(labelWithString:"")
    private let accession=NSTextField(labelWithString:"")
    private let pin=NSButton()
    init() {
        super.init(frame:NSRect(x:0,y:0,width:244,height:43))
        identifier=Self.reuse
        name.font = .systemFont(ofSize:12.5,weight:.semibold)
        accession.font = .monospacedSystemFont(ofSize:10,weight:.regular)
        accession.textColor = .secondaryLabelColor
        for label in [name,accession] {
            label.lineBreakMode = .byTruncatingMiddle
            label.maximumNumberOfLines=1
            addSubview(label)
        }
        pin.isBordered=false;pin.imagePosition = .imageOnly
        pin.setButtonType(.momentaryChange)
        addSubview(pin)
    }
    required init?(coder:NSCoder){fatalError("Use init()")}
    func show(_ feature:Feature,pinned:Bool,target:AnyObject,action:Selector) {
        name.stringValue=feature.label
        accession.stringValue=feature.accession
        accession.isHidden=feature.accession==feature.label
        toolTip=accession.isHidden ? feature.label:feature.label+" · "+feature.accession
        pin.tag=feature.id;pin.target=target;pin.action=action
        let description=(pinned ? "Unpin ":"Pin ")+feature.label
        pin.image=NSImage(systemSymbolName:pinned ? "pin.fill":"pin",accessibilityDescription:description)
        pin.contentTintColor=pinned ? .systemBlue:.secondaryLabelColor
        pin.toolTip=description;pin.setAccessibilityLabel(description)
        needsLayout=true
    }
    override func layout() {
        super.layout()
        let w=max(0,bounds.width-42)
        name.frame=NSRect(x:6,y:accession.isHidden ? 13:20,width:w,height:17)
        accession.frame=NSRect(x:6,y:5,width:w,height:14)
        pin.frame=NSRect(x:bounds.width-32,y:8,width:26,height:26)
    }
}
