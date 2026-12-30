import Foundation
import CoreGraphics
import ImageIO

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
for base in [16,32,128,256,512] {
    for retina in [false,true] {
        let n=base*(retina ? 2 : 1)
        let url=dir.appendingPathComponent("icon_\(base)x\(base)\(retina ? "@2x" : "").png")
        guard let src=CGImageSourceCreateWithURL(url as CFURL,nil),
              let image=CGImageSourceCreateImageAtIndex(src,0,nil), image.width==n, image.height==n else { exit(1) }
        let c=CGContext(data:nil,width:n,height:n,bitsPerComponent:8,bytesPerRow:4*n,
                        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(image,in:CGRect(x:0,y:0,width:n,height:n))
        let data=c.data!.assumingMemoryBound(to:UInt8.self)
        var left=n,right=0,top=n,bottom=0
        for y in 0..<n {
            for x in 0..<n where data[(y*n+x)*4+3] >= 200 {
                left=min(x,left);right=max(x,right);top=min(y,top);bottom=max(y,bottom)
            }
        }
        let margin=Int((Double(n)*100/1024.0).rounded())
        let actual=[left,n-1-right,top,n-1-bottom]
        if actual.contains(where:{abs($0-margin)>1}) || n==1024 && actual != [100,100,100,100] {
            print("unexpected alpha bounds", n, actual)
            exit(2)
        }
    }
}
print("PASS ten ICNS images; 1024 master alpha>=200 bounds [100,924) x [100,924)")
