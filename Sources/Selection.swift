import SwiftUI

enum SelectionMode: Int32,CaseIterable {
    case replace=0,add,intersect,subtract
    var title:String {
        switch self {
        case .replace:return "Replace selection"
        case .add:return "Add to selection"
        case .intersect:return "Keep matches in selection"
        case .subtract:return "Remove from selection"
        }
    }
}

struct SelectionSnapshot {
    let mask:Selection?
    let count:Int
}

struct SelectionPanel:View {
    @ObservedObject var model:Explorer
    let c:Coloring
    @State private var levels=Set<Int>()
    @State private var query=""
    @State private var low=""
    @State private var high=""
    @Environment(\.dismiss) private var dismiss
    private var from:Float {Float(low) ?? .nan}
    private var to:Float {Float(high) ?? .nan}
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Text("Select by "+c.title.lowercased()).font(.headline).lineLimit(2)
            if model.selection != nil {
                Text("\(model.selectionCount.formatted()) cells selected").font(.callout).foregroundStyle(.secondary)
                Picker("Combine",selection:$model.selectionMode) {
                    ForEach(SelectionMode.allCases,id:\.self) { op in Text(op.title).tag(op) }
                }.labelsHidden().frame(maxWidth:.infinity)
                Text("Applies to the next filter, rectangle or lasso.").font(.caption).foregroundStyle(.secondary)
            }
            if c.isCategorical {categories}
            else {
                HStack {
                    VStack(alignment:.leading) { Text("Minimum"); TextField("From",text:$low) }
                    VStack(alignment:.leading) { Text("Maximum"); TextField("Through",text:$high) }
                }
                Text("Includes both endpoints. Missing values are excluded.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Cancel"){dismiss()}.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Apply filter") {
                    model.filter(c,from:from,to:to,allowed:levels);dismiss()
                }.keyboardShortcut(.defaultAction).disabled(c.isCategorical ? levels.isEmpty : !from.isFinite || !to.isFinite || from>to)
            }
            Divider()
            Toggle("Hide other cells",isOn:$model.style.hideOthers)
            if model.selection != nil {
                HStack {
                    Button("Invert") { model.invertSelection();dismiss() }
                    Button("Fit selection") { model.fitSelection();dismiss() }.disabled(model.selectionCount==0)
                    Spacer()
                    Button("Clear") { model.clearSelection();dismiss() }
                }.controlSize(.small)
            }
        }.padding(16).frame(width:306).font(.system(size:12))
        .onAppear {
            low=String(c.low);high=String(c.high)
            if let i=model.focus {levels.insert(i)}
        }
    }
    private var categories:some View {
        let visible=c.largest.filter {query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)}
        return VStack(spacing:8) {
            if c.largest.count>8 {TextField("Filter groups",text:$query)}
            HStack {
                Text("\(levels.count) checked").foregroundStyle(.secondary)
                Spacer()
                Button("All shown"){levels.formUnion(visible.map(\.id))}.buttonStyle(.link)
                Button("None"){levels.removeAll()}.buttonStyle(.link)
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:8) {
                    ForEach(visible){ group in
                        Toggle(isOn:Binding(get:{levels.contains(group.id)},set:{ on in
                            if on {levels.insert(group.id)} else {levels.remove(group.id)}
                        })) {
                            HStack {
                                Circle().fill(Color(Palette.group(group.id,light:model.style.light))).frame(width:8,height:8)
                                Text(group.name).lineLimit(2)
                            }
                        }.toggleStyle(.checkbox)
                    }
                }
            }.frame(height:min(202,CGFloat(max(1,c.largest.count))*29))
        }
    }
}
