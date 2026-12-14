import Foundation

/// Constructed once on the file queue. Only small vectors of matching row
/// indices cross the search boundary, including for duplicate symbols.
struct FeatureLookup {
    private var strings=[UInt8]()
    private var offsets=[UInt32](arrayLiteral:0)
    private let count:Int
    init(_ features:[Feature]) {
        count=features.count
        strings.reserveCapacity(24*count);offsets.reserveCapacity(2*count+1)
        for f in features {
            let name=f.label.uppercased()
            strings.append(contentsOf:name.utf8);offsets.append(UInt32(strings.count))
            if f.accession != f.label {strings.append(contentsOf:f.accession.uppercased().utf8)}
            offsets.append(UInt32(strings.count))
        }
    }
    func matches(_ query:String)->[Int] {
        let q=Array(query.trimmingCharacters(in:.whitespacesAndNewlines).uppercased().utf8)
        if q.isEmpty {return Array(0..<count)}
        guard count>0,!strings.isEmpty else {return []}
        var hits=[Int](repeating:0,count:count), ranks=[UInt8](repeating:0,count:count)
        let found=glass_search(strings,offsets,count,q,q.count,&hits,&ranks)
        hits.removeLast(count-found)
        return hits
    }
}
