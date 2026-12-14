import Foundation
import simd

// Orthographic camera. Both the shader and the selection kernels receive
// the same translation and rotation rows. All angles are in radians.
struct Rotation {
    let origin:SIMD4<Float>
    let right:SIMD4<Float>
    let up:SIMD4<Float>
    let front:SIMD4<Float>
    init(_ view:Camera,_ d:Depth) {
        let c=cos(view.yaw),s=sin(view.yaw)
        let a=cos(view.pitch),b=sin(view.pitch)
        origin=SIMD4(d.origin,1/d.extent)
        right=[c,0,s,0]
        up=[b*s,a,-b*c,0]
        front=[-a*s,b,a*c,0]
    }
    func point(_ xy:SIMD2<Float>,z:Float)->SIMD2<Float> {
        let p=SIMD4(xy.x-origin.x,xy.y-origin.y,z-origin.z,0)
        return [simd_dot(p,right),simd_dot(p,up)]
    }
}

extension Camera {
    func project(_ xy:SIMD2<Float>,z:Float,for map:Embedding)->SIMD2<Float> {
        guard let d=map.depth else {return xy}
        return Rotation(self,d).point(xy,z:z)
    }
    func positions(_ map:Embedding) throws -> Values {
        guard let d=map.depth else {return map.xy}
        let r=Rotation(self,d)
        let m=[r.origin.x,r.origin.y,r.origin.z,r.right.x,r.right.y,r.right.z,r.up.x,r.up.y,r.up.z]
        let out=try Values(map.cells*2)
        glass_project(map.xy.pointer,d.values.pointer,map.cells,m,out.pointer)
        return out
    }
}

import SwiftUI

struct AxisCompass:View {
    let camera:Camera
    let map:Embedding
    let depth:Depth
    var body:some View {
        Canvas { context,size in
            let r=Rotation(camera,depth)
            let origin=CGPoint(x:size.width/2,y:size.height/2)
            let names=[map.axes.0+1,map.axes.1+1,depth.axis+1]
            let colors=[Color(Palette.rgb(0xff9990)),Ink.aqua,Ink.accent]
            for i in [0,1,2].sorted(by:{r.front[$0]<r.front[$1]}) {
                let x=CGFloat(r.right[i]),y = -CGFloat(r.up[i])
                let tip=CGPoint(x:origin.x+x*24,y:origin.y+y*24)
                var line=Path()
                line.move(to:origin);line.addLine(to:tip)
                context.opacity=r.front[i] < -0.05 ? 0.60:1
                context.stroke(line,with:.color(colors[i]),style:StrokeStyle(lineWidth:2,lineCap:.round))
                context.fill(Path(ellipseIn:CGRect(x:tip.x-2.5,y:tip.y-2.5,width:5,height:5)),with:.color(colors[i]))
                let offset=CGPoint(x:origin.x+x*34,y:origin.y+y*34)
                let label=Text(String(names[i])).font(.system(size:10,weight:.semibold,design:.monospaced)).foregroundColor(colors[i])
                context.draw(label,at:offset,anchor:.center)
            }
        }.frame(width:86,height:86).background(Ink.panel.opacity(0.87),in:Circle())
            .padding(12).allowsHitTesting(false).accessibilityLabel("Axes \(map.axes.0+1), \(map.axes.1+1), \(depth.axis+1)")
    }
}
