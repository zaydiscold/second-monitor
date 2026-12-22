// Draws the app icon: swift tools/icon.swift && iconutil -c icns build/AppIcon.iconset -o Info/AppIcon.icns
import AppKit
try! FileManager.default.createDirectory(atPath: "build/AppIcon.iconset", withIntermediateDirectories: true)
for (pt, k) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let n = pt * k, s = CGFloat(n) / 1024
    let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: s, y: s)
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ color: UInt32) {
        c.setFillColor(CGColor(red: CGFloat(color >> 16) / 255, green: CGFloat(color >> 8 & 255) / 255, blue: CGFloat(color & 255) / 255, alpha: 1))
        c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)); c.fillPath()
    }
    box(100, 100, 824, 824, 186, 0x201A16)
    box(470, 340, 350, 250, 30, 0x6B5F54)   // the Mac, behind on the right
    box(580, 296, 130, 22, 11, 0x6B5F54)
    box(196, 400, 440, 300, 36, 0x201A16)   // a gap around the front screen
    box(214, 418, 404, 264, 26, 0xF0A35E)   // the extra screen, lit, on the left
    box(346, 362, 140, 26, 13, 0xF0A35E)
    let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "build/AppIcon.iconset/icon_\(pt)x\(pt)\(k == 2 ? "@2x" : "").png"))
}
