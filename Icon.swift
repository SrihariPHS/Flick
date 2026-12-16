import AppKit
// Run with swift Icon.swift, then iconutil -c icns Flick.iconset.
try FileManager.default.createDirectory(atPath:"Flick.iconset",withIntermediateDirectories:true)
for size in [16,32,128,256,512] {
 for scale in [1,2] {
    let n=size*scale
    let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)
    let k=CGFloat(n)/1024
    NSGraphicsContext.current!.cgContext.scaleBy(x:k,y:k)
    let tile=NSBezierPath(roundedRect:NSRect(x:100,y:100,width:824,height:824),xRadius:188,yRadius:188)
    let c=NSGraphicsContext.current!.cgContext
    NSColor(srgbRed:0.245,green:0.75,blue:0.975,alpha:1).setFill()
    tile.fill()
    func glass(_ shape:NSBezierPath,_ depth:CGFloat){
        c.saveGState()
        shape.addClip()
        for (dy,blur,alpha) in [(-14.0,30.0,0.66),(10.0,22.0,0.36),(-3.0,6.0,0.84)] {
            let outside=NSBezierPath(rect:shape.bounds.insetBy(dx:-140,dy:-140))
            outside.append(shape);outside.windingRule = .evenOdd
            c.setShadow(offset:CGSize(width:0,height:dy*k*depth),blur:blur*k*depth,color:NSColor.white.withAlphaComponent(alpha).cgColor)
            NSColor.white.setFill();outside.fill()
        }
        c.restoreGState()
    }
    glass(tile,1)
    let mark=NSBezierPath()
    mark.move(to:NSPoint(x:475,y:537))
    mark.curve(to:NSPoint(x:521,y:556),controlPoint1:NSPoint(x:474,y:565),controlPoint2:NSPoint(x:501,y:575))
    mark.line(to:NSPoint(x:681,y:404))
    mark.curve(to:NSPoint(x:667,y:361),controlPoint1:NSPoint(x:701,y:385),controlPoint2:NSPoint(x:692,y:364))
    mark.line(to:NSPoint(x:623,y:356))
    mark.curve(to:NSPoint(x:614,y:345),controlPoint1:NSPoint(x:615,y:355),controlPoint2:NSPoint(x:611,y:352))
    mark.line(to:NSPoint(x:647,y:269))
    mark.curve(to:NSPoint(x:578,y:240),controlPoint1:NSPoint(x:666,y:223),controlPoint2:NSPoint(x:598,y:194))
    mark.line(to:NSPoint(x:546,y:317))
    mark.curve(to:NSPoint(x:534,y:319),controlPoint1:NSPoint(x:543,y:324),controlPoint2:NSPoint(x:540,y:325))
    mark.line(to:NSPoint(x:500,y:289))
    mark.curve(to:NSPoint(x:458,y:311),controlPoint1:NSPoint(x:480,y:271),controlPoint2:NSPoint(x:456,y:284))
    mark.close()
    for i in [0,1,2,3,4,5] {
        let ray=NSBezierPath(roundedRect:NSRect(x:635,y:528,width:115,height:49),xRadius:24.5,yRadius:24.5)
        var t=AffineTransform()
        t.translate(x:495,y:553);t.rotate(byDegrees:CGFloat(i)*45);t.translate(x:-495,y:-553)
        ray.transform(using:t);mark.append(ray)
    }
    c.saveGState()
    c.setShadow(offset:CGSize(width:0,height:-10*k),blur:19*k,color:NSColor(srgbRed:0,green:0.29,blue:0.63,alpha:0.35).cgColor)
    NSColor(srgbRed:0.93,green:0.986,blue:1,alpha:1).setFill();mark.fill()
    c.restoreGState()
    glass(mark,0.42)
    try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"Flick.iconset/icon_\(size)x\(size)\(scale==2 ? "@2x":"").png"))
 }
}
