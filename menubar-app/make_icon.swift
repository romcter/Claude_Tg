// Renders the app icon (1024x1024 PNG). Usage: swift make_icon.swift out.png
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// macOS icon grid: 824pt rounded square centered in 1024 canvas.
let inset: CGFloat = 100
let tile = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
ctx.addPath(tilePath); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()

// Background gradient: warm coral -> deep indigo
ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [NSColor(red: 0.97, green: 0.55, blue: 0.36, alpha: 1).cgColor,
                             NSColor(red: 0.42, green: 0.27, blue: 0.78, alpha: 1).cgColor] as CFArray,
                    locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])
ctx.restoreGState()

// Chat bubble
let bubble = CGRect(x: 215, y: 330, width: 594, height: 420)
let bp = CGMutablePath()
bp.addRoundedRect(in: bubble, cornerWidth: 110, cornerHeight: 110)
// tail (bottom-left)
bp.move(to: CGPoint(x: 300, y: 345))
bp.addLine(to: CGPoint(x: 250, y: 235))
bp.addLine(to: CGPoint(x: 410, y: 340))
bp.closeSubpath()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.25).cgColor)
ctx.addPath(bp); ctx.setFillColor(NSColor(white: 1, alpha: 0.97).cgColor); ctx.fillPath()
ctx.restoreGState()

// ">_" prompt inside bubble
let ink = NSColor(red: 0.30, green: 0.20, blue: 0.55, alpha: 1).cgColor
ctx.setStrokeColor(ink); ctx.setLineWidth(56); ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.move(to: CGPoint(x: 340, y: 640)); ctx.addLine(to: CGPoint(x: 450, y: 540)); ctx.addLine(to: CGPoint(x: 340, y: 440))
ctx.strokePath()
ctx.setStrokeColor(NSColor(red: 0.95, green: 0.50, blue: 0.32, alpha: 1).cgColor)
ctx.move(to: CGPoint(x: 520, y: 440)); ctx.addLine(to: CGPoint(x: 680, y: 440))
ctx.strokePath()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("Wrote \(out)")
