import MetalKit

// Compare every displayed byte against an independent full recomputation.
// Include odd surface dimensions, ties, invalid data and overlapping points.
enum GridCheck {
    static func run() throws {
        let gpu=try GPU.shared.get()
        let renderer=PlotRenderer(gpu)
        let count=800_003
        let xy=try Values(count*2), groups=try Values(count), measurements=try Values(count)
        let sparse=try Selection(count), even=try Selection(count)
        for i in 0..<count {
            let j=i%428561
            xy[2*i]=Float((j*19)%921-460)/415
            xy[2*i+1]=Float((j*111)%761-380)/378
            measurements[i]=i%11==0 ? 9 : 0
            groups[i]=Float(i%8)
            sparse[i]=i%19==0 ? 1:0
            even[i]=i%2==0 ? 1:0
        }
        xy[0] = .nan; xy[3] = .infinity; xy[5] = -.infinity
        let map=Embedding(key:"check",axes:(0,1),xy:xy,bounds:GlassBounds(x0:-1.11,y0:-1.01,x1:1.11,y1:1.01))
        let labels=Coloring.categorical("group",groups,(0..<8).map(String.init),map)
        let gene=Coloring.continuous("test",measurements,gene:0)
        let alternate=Coloring.continuous("other",groups,gene:1)
        let numeric=Coloring.continuous("value",measurements)
        let width=803,height=615
        let a=try renderer.texture(width:width,height:height)
        let b=try renderer.texture(width:width,height:height)
        var images=0
        func render(_ scene:SceneData,_ target:MTLTexture,_ r:PlotRenderer) throws ->[UInt32] {
            let cmd=try r.render(scene,to:target,scale:2,moving:false)
            cmd.waitUntilCompleted()
            if let error=cmd.error { throw error }
            var bytes=[UInt32](repeating:0,count:width*height)
            bytes.withUnsafeMutableBytes {
                target.getBytes($0.baseAddress!,bytesPerRow:width*4,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0)
            }
            return bytes
        }
        @discardableResult
        func compare(_ dx:Float,_ dy:Float,_ hit:Bool,_ color:Coloring,mask:Selection?=nil,focus:Int = -1,
                     zoom:Float=1,style:Style=Style()) throws ->[UInt32] {
            var camera=Camera(zoom:zoom)
            let k=camera.scale(map,CGSize(width:width,height:height))
            camera.offset=SIMD2(dx,-dy)/k
            let scene=SceneData(map:map,color:color,mask:mask,focus:focus,style:style,camera:camera)
            let test=try render(scene,a,renderer)
            try check(renderer.reusedGrid==hit,"unexpected grid hit at image \(images)")
            let reference=try render(scene,b,PlotRenderer(gpu))
            try check(test==reference,"cached pixels differ at image \(images)")
            try check(test.contains(where:{$0 != test[0]}),"blank image \(images)")
            images+=1
            return test
        }
        let first=try compare(0,0,false,labels)
        try check(try compare(40,-10,true,labels) != first,"pan did not change image")
        try compare(-76,76,true,labels)
        try check(try compare(0,0,true,labels)==first,"return to origin")
        try compare(0,0,true,numeric)
        try compare(4,3,false,gene)
        try compare(40,30,true,gene)
        try compare(11,-16,false,alternate)
        try compare(40,31,false,labels,mask:sparse)
        try compare(44,34,true,labels,mask:sparse)
        try compare(44,34,false,labels,mask:even)
        try compare(60,23,false,labels,mask:even,focus:4)
        try compare(55,23,true,labels,mask:even,focus:4)
        var style=Style()
        style.hideOthers=true
        try compare(55,23,false,labels,mask:even,focus:4,style:style)
        style.light=true; style.size=1.8
        try compare(40,25,true,labels,mask:even,focus:4,style:style)
        try compare(45,32,false,labels,mask:even,focus:2,style:style)
        try compare(0,0,false,labels)
        try compare(84,0,false,labels)
        try compare(84,0.25,false,labels)
        try compare(23,-15.75,true,labels)
        try compare(17,-9.75,false,labels,zoom:1.5)
        try compare(-4,1.25,true,labels,zoom:1.5)
        try compare(-4,1.25,false,labels,zoom:2.0)
        try compare(1,1.25,true,labels,zoom:2.0)
        try compare(0,0,false,labels)
        print("verified \(images) Metal images pixel for pixel against freshly computed views")
    }
}
