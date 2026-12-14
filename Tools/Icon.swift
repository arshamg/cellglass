import AppKit
let folder=URL(fileURLWithPath:".build/Cellglass.iconset")
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
func color(_ n:Int,_ alpha:CGFloat=1) -> NSColor {
    NSColor(srgbRed:CGFloat(n>>16)/255,green:CGFloat((n>>8)&255)/255,blue:CGFloat(n&255)/255,alpha:alpha)
}
for base in [16,32,128,256,512] {
    for q in [1,2] {
        let size=base*q
        let image=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:size,pixelsHigh:size,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:image)
        let cg=NSGraphicsContext.current!.cgContext
        cg.scaleBy(x:CGFloat(size)/1024,y:CGFloat(size)/1024)
        let baseShape=NSBezierPath(roundedRect:CGRect(x:95,y:95,width:834,height:834),xRadius:194,yRadius:194)
        cg.saveGState()
        cg.setShadow(offset:.init(width:0,height:-15),blur:25,color:color(0x101629,0.5).cgColor)
        color(0x253B57).setFill();baseShape.fill()
        cg.restoreGState()
        NSGradient(starting:color(0x11172E),ending:color(0x2E4260))!.draw(in:baseShape,angle:75)
        baseShape.lineWidth=4;color(0x9AC6FF,0.55).setStroke();baseShape.stroke()
        // A C-shaped field of points, sampled deterministically for each icon size.
        for ring in 0..<(size<64 ? 2:5) {
            let radius=CGFloat(size<64 ? 204+ring*105:156+ring*48)
            let count=(size<64 ? 9:18)+ring*3
            for j in 0..<count {
                let u=Double(j)/Double(count-1)
                let a=CGFloat((0.215+u*1.57+0.022*sin(Double(ring)*2+u*8))*Double.pi)
                let x=500+radius*cos(a),y=512+radius*sin(a)
                let diam=CGFloat(size<64 ? 84:42)-CGFloat(ring)*2
                let dot=NSBezierPath(ovalIn:NSRect(x:x-diam/2,y:y-diam/2,width:diam,height:diam))
                let colors=[0xFBC17D,0xFB999A,0xB69DF6,0x7AB7FF,0x5FDFD2,0x96F4D4]
                color(colors[min(5,Int(u*5.6))]).setFill(); dot.fill()
            }
        }
        color(0xE4F9FF).setFill();NSBezierPath(ovalIn:NSRect(x:451,y:460,width:104,height:104)).fill()
        NSGraphicsContext.restoreGraphicsState()
        try image.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent("icon_\(base)x\(base)\(q==2 ? "@2x":"").png"))
    }
}

// Assemble PNG representations directly. Works without iconutil's LaunchServices connection.
func length(_ n:Int) -> Data {
    var word=UInt32(n).bigEndian
    return withUnsafeBytes(of:&word){Data($0)}
}
var representations=Data()
for (key,filename) in [("icp4","16x16"),("ic11","16x16@2x"),("icp5","32x32"),("ic12","32x32@2x"),
                      ("ic07","128x128"),("ic13","128x128@2x"),("ic08","256x256"),("ic14","256x256@2x"),
                      ("ic09","512x512"),("ic10","512x512@2x")] {
    let content=try Data(contentsOf:folder.appendingPathComponent("icon_\(filename).png"))
    representations+=Data(key.utf8)+length(content.count+8)+content
}
try (Data("icns".utf8)+length(representations.count+8)+representations).write(to:URL(fileURLWithPath:".build/Cellglass.icns"))

