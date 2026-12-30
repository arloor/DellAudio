// App artwork is vector-drawn into each native resource size. The 1024px
// master uses the macOS rounded-square grid with a 100px clear margin.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

func icon(_ size: Int) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(size)/1024
    context.scaleBy(x: scale, y: scale)
    let shape = CGMutablePath()
    shape.move(to: .init(x: 337, y: 100))
    shape.addLine(to: .init(x: 687, y: 100))
    shape.addCurve(to: .init(x: 924,y: 337), control1: .init(x: 838.6,y: 100), control2: .init(x: 924,y: 185.4))
    shape.addLine(to: .init(x: 924, y: 687))
    shape.addCurve(to: .init(x: 687,y: 924), control1: .init(x: 924,y: 838.6), control2: .init(x: 838.6,y: 924))
    shape.addLine(to: .init(x: 337,y: 924))
    shape.addCurve(to: .init(x: 100,y: 687), control1: .init(x: 185.4,y: 924), control2: .init(x: 100,y: 838.6))
    shape.addLine(to: .init(x: 100,y: 337))
    shape.addCurve(to: .init(x: 337,y: 100), control1: .init(x: 100,y: 185.4), control2: .init(x: 185.4,y: 100))
    shape.closeSubpath()
    func rgb(_ x: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: space, components: [CGFloat(x >> 16)/255, CGFloat((x >> 8) & 255)/255,
                                              CGFloat(x & 255)/255,a])!
    }
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0,height: -10*scale), blur: 14*scale, color: rgb(0,0.28))
    context.setFillColor(rgb(0x14265E))
    context.addPath(shape)
    context.fillPath()
    context.restoreGState()
    context.addPath(shape)
    context.clip()
    let bg = CGGradient(colorsSpace: space, colors: [rgb(0x086FA9),rgb(0x173D85),rgb(0x151A4D)] as CFArray,
                        locations:[0,0.47,1])!
    context.drawLinearGradient(bg, start: CGPoint(x: 214, y: 924), end: CGPoint(x: 763, y: 100),
                               options:[.drawsAfterEndLocation,.drawsBeforeStartLocation])
    let glow = CGGradient(colorsSpace: space, colors: [rgb(0x0EDBCD,0.64),rgb(0x0EDBCD,0)] as CFArray,
                          locations:[0,1])!
    context.drawRadialGradient(glow, startCenter: .init(x: 260,y: 927), startRadius: 0,
                               endCenter: .init(x: 260,y: 927), endRadius: 683, options: [])
    context.setStrokeColor(rgb(0xFFFFFF,0.27))
    context.setLineWidth(7)
    context.addPath(shape)
    context.strokePath()
    let small = size <= 32
    context.setLineWidth(small ? 63 : 44)
    context.setLineCap(.round)
    context.saveGState()
    context.setShadow(offset: .init(width:0,height:-10*scale), blur:14*scale, color:rgb(0x08183B,0.42))
    context.setStrokeColor(rgb(0xF6FDFF))
    context.addPath(CGPath(roundedRect: .init(x:216,y:355,width:592,height:398), cornerWidth:59, cornerHeight:59, transform:nil))
    context.strokePath()
    context.move(to:.init(x:512,y:331))
    context.addLine(to:.init(x:512,y:251))
    context.move(to:.init(x:392,y:251))
    context.addLine(to:.init(x:632,y:251))
    context.strokePath()
    context.restoreGState()
    context.setLineWidth(small ? 56 : 40)
    let bars: [CGFloat] = small ? [28,110,190,94,36] : [26,86,156,236,114,66,22]
    for (i,h) in bars.enumerated() {
        let x = 512 + (CGFloat(i)-CGFloat(bars.count-1)/2)*(small ? 88 : 62)
        context.setStrokeColor(rgb(i == bars.count/2 ? 0xDCFFF7 : 0x55F3DE))
        context.move(to:.init(x:x,y:554-h/2))
        context.addLine(to:.init(x:x,y:554+h/2))
        context.strokePath()
    }
    return context.makeImage()!
}

guard CommandLine.arguments.count == 2 else { exit(64) }
let folder = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
for base in [16,32,128,256,512] {
    for retina in [false,true] {
        let rendered = icon(retina ? base * 2 : base)
        let file = folder.appendingPathComponent("icon_\(base)x\(base)\(retina ? "@2x" : "").png")
        let dst = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dst,rendered,nil)
        precondition(CGImageDestinationFinalize(dst))
    }
}
