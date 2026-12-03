// Renders the Arcty app icon with CoreGraphics: an arch (the "Arc") over a terminal cursor (the "tty").
//   swift scripts/icon/make_icon.swift <concept a|b|c> <out.png> [size] [ios]
// "ios" renders the iPhone app's icon: full bleed, opaque (iOS applies its own mask), glyph scaled
// to keep the same proportions.
// Concept "a" is the shipped icon; "b" (">_" in an arc) and "c" (cursor under an arc) are the
// alternatives that were considered. Regenerate Resources/AppIcon.icns with scripts/icon/build_icns.sh.
// The icon follows the macOS grid: an 824 pt squircle centered on a 1024 pt canvas.
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let concept = args.count > 1 ? args[1] : "a"
let out = args.count > 2 ? args[2] : "icon.png"
let size = args.count > 3 ? Int(args[3]) ?? 1024 : 1024
let ios = args.count > 4 && args[4] == "ios"

let s = CGFloat(size) / 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.scaleBy(x: s, y: s)

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

if ios {
    let full = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    let light = CGGradient(colorsSpace: space, colors: [rgb(0x232329), rgb(0x141417)] as CFArray, locations: [0, 1])!
    ctx.addRect(full)
    ctx.clip()
    ctx.drawLinearGradient(light, start: CGPoint(x: 512, y: 1024), end: CGPoint(x: 512, y: 400), options: [.drawsAfterEndLocation])
    // Same glyph-to-tile ratio as the macOS squircle (824 pt).
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 1024 / 824, y: 1024 / 824)
    ctx.translateBy(x: -512, y: -512)
} else {
    // Squircle body with the standard macOS drop shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: rgb(0x000000, 0.35))
    ctx.addPath(squircle)
    ctx.setFillColor(rgb(0x141417))
    ctx.fillPath()
    ctx.restoreGState()

    // Quiet top light: one gray step, no color gradient.
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let light = CGGradient(colorsSpace: space, colors: [rgb(0x232329), rgb(0x141417)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(light, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 420), options: [])
    // Hairline contact ring.
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184, cornerHeight: 184, transform: nil))
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.08))
    ctx.setLineWidth(3)
    ctx.strokePath()
    ctx.restoreGState()
}

let blue = rgb(0x2B8FFF)
let white = rgb(0xF0F0F2)

switch concept {
case "b":
    // ">_" prompt inside an open arc.
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(blue)
    ctx.setLineWidth(56)
    ctx.addArc(center: CGPoint(x: 512, y: 512), radius: 268, startAngle: .pi * 0.15, endAngle: .pi * 1.85, clockwise: false)
    ctx.strokePath()
    ctx.setStrokeColor(white)
    ctx.setLineWidth(52)
    ctx.move(to: CGPoint(x: 400, y: 600))
    ctx.addLine(to: CGPoint(x: 500, y: 512))
    ctx.addLine(to: CGPoint(x: 400, y: 424))
    ctx.strokePath()
    ctx.move(to: CGPoint(x: 548, y: 420))
    ctx.addLine(to: CGPoint(x: 640, y: 420))
    ctx.strokePath()
case "c":
    // A single cursor block under a thin arc of light.
    ctx.setLineCap(.round)
    ctx.setStrokeColor(blue)
    ctx.setLineWidth(40)
    ctx.addArc(center: CGPoint(x: 512, y: 470), radius: 250, startAngle: .pi * 0.22, endAngle: .pi * 0.78, clockwise: false)
    ctx.strokePath()
    let cursor = CGRect(x: 512 - 85, y: 330, width: 170, height: 250)
    ctx.addPath(CGPath(roundedRect: cursor, cornerWidth: 34, cornerHeight: 34, transform: nil))
    ctx.setFillColor(white)
    ctx.fillPath()
default:
    // "a": an arch (the Arc) over a terminal cursor block.
    ctx.setLineCap(.round)
    ctx.setStrokeColor(blue)
    ctx.setLineWidth(96)
    // Optically centered: arch top (incl. stroke) at 742, leg caps and cursor bottom at 280.
    ctx.addArc(center: CGPoint(x: 512, y: 480), radius: 214, startAngle: 0, endAngle: .pi, clockwise: false)
    ctx.addLine(to: CGPoint(x: 298, y: 328))
    ctx.move(to: CGPoint(x: 726, y: 480))
    ctx.addLine(to: CGPoint(x: 726, y: 328))
    ctx.strokePath()
    let cursor = CGRect(x: 512 - 62, y: 280, width: 124, height: 196)
    ctx.addPath(CGPath(roundedRect: cursor, cornerWidth: 26, cornerHeight: 26, transform: nil))
    ctx.setFillColor(white)
    ctx.fillPath()
}

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
