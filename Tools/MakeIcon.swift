#!/usr/bin/env swift
//
//  MakeIcon.swift
//  Draws the app icon and writes the complete AppIcon set.
//  Usage:  swift Tools/MakeIcon.swift [preview.png]
//
//  Deliberately a script in the repo: the icon stays reproducible instead
//  of being a binary nobody can regenerate. With a file name it writes one
//  1024 pixel picture there and leaves the set alone.
//
//  The picture: a llama looking out of a dial. The ring is a gauge three quarters
//  full, in the green the app uses for a running server.
//

import AppKit
import Foundation

let outputPath = "Resources/Assets.xcassets/AppIcon.appiconset"
let canvas: CGFloat = 1024
// Apple's grid for macOS: the rounded square takes 824 of the 1024 points, the rest is room for its shadow.
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
let corner: CGFloat = 185

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}

let night = [color(0.09, 0.16, 0.20), color(0.03, 0.06, 0.09)]
let mint = color(0.42, 0.95, 0.76)
let green = color(0.13, 0.74, 0.55)
let wool = [color(1.00, 0.99, 0.96), color(0.86, 0.92, 0.90)]
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
}

/// The llama's head and neck, facing right, in a unit square with the origin at the bottom left.
func llama(in box: CGRect) -> CGPath {
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: box.minX + x * box.width, y: box.minY + y * box.height) }
    let path = CGMutablePath()
    // Neck and head in one outline: up the back, over the skull, out to the muzzle, down the throat.
    path.move(to: point(0.30, -0.45))
    path.addCurve(to: point(0.31, 0.60), control1: point(0.27, 0.00), control2: point(0.28, 0.40))
    path.addCurve(to: point(0.52, 0.80), control1: point(0.32, 0.73), control2: point(0.41, 0.80))
    path.addCurve(to: point(0.80, 0.66), control1: point(0.64, 0.80), control2: point(0.74, 0.74))
    path.addCurve(to: point(0.79, 0.54), control1: point(0.84, 0.62), control2: point(0.84, 0.56))
    path.addCurve(to: point(0.61, 0.47), control1: point(0.73, 0.51), control2: point(0.66, 0.50))
    path.addCurve(to: point(0.61, -0.45), control1: point(0.57, 0.30), control2: point(0.59, 0.00))
    path.closeSubpath()
    // Two ears, leaning apart a little.
    for (foot, tip, lean) in [(CGFloat(0.37), CGFloat(0.33), CGFloat(-0.05)), (0.53, 0.56, 0.04)] {
        path.move(to: point(foot - 0.055, 0.72))
        path.addCurve(to: point(tip, 1.0), control1: point(foot - 0.075 + lean, 0.86), control2: point(tip - 0.03, 0.97))
        path.addCurve(to: point(foot + 0.06, 0.74), control1: point(tip + 0.05, 0.96), control2: point(foot + 0.085 + lean, 0.86))
        path.closeSubpath()
    }
    return path
}

func draw(in context: CGContext) {
    let shape = CGPath(roundedRect: plate, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // The plate with the soft shadow every macOS icon sits on.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0, 0, 0, 0.35))
    context.addPath(shape)
    context.setFillColor(night[1])
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(shape)
    context.clip()
    context.drawLinearGradient(gradient(night), start: CGPoint(x: 512, y: plate.maxY), end: CGPoint(x: 512, y: plate.minY), options: [])
    // A glow behind the dial, as if the gauge lit the plate.
    context.drawRadialGradient(gradient([color(0.13, 0.74, 0.55, 0.34), color(0.13, 0.74, 0.55, 0)]),
                               startCenter: CGPoint(x: 512, y: 512), startRadius: 0,
                               endCenter: CGPoint(x: 512, y: 512), endRadius: 430, options: [])
    // A thin light edge along the top, like glass.
    context.addPath(CGPath(roundedRect: plate.insetBy(dx: 3, dy: 3), cornerWidth: corner - 3, cornerHeight: corner - 3, transform: nil))
    context.setStrokeColor(color(1, 1, 1, 0.10))
    context.setLineWidth(6)
    context.strokePath()
    context.restoreGState()

    let center = CGPoint(x: 512, y: 512)
    let radius: CGFloat = 286
    let width: CGFloat = 54
    // The gauge opens at the bottom: 270 degrees from lower left, clockwise, to lower right.
    let start = CGFloat.pi * 1.25, end = -CGFloat.pi * 0.25
    let filled = start - (start - end) * 0.75

    context.setLineCap(.round)
    context.setLineWidth(width)
    context.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: true)
    context.setStrokeColor(color(1, 1, 1, 0.09))
    context.strokePath()

    // The filled part, mint at its start and green at its end; stroked to a path so a gradient can fill it.
    context.saveGState()
    context.setShadow(offset: .zero, blur: 36, color: color(0.25, 0.95, 0.70, 0.55))
    let arc = CGMutablePath()
    arc.addArc(center: center, radius: radius, startAngle: start, endAngle: filled, clockwise: true)
    context.addPath(arc.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1))
    context.clip()
    context.drawLinearGradient(gradient([mint, green]), start: CGPoint(x: 230, y: 330), end: CGPoint(x: 800, y: 700), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()

    // The knob where the gauge stands.
    let knob = CGPoint(x: center.x + cos(filled) * radius, y: center.y + sin(filled) * radius)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: color(0, 0, 0, 0.45))
    context.setFillColor(color(1, 1, 1))
    context.fillEllipse(in: CGRect(x: knob.x - 40, y: knob.y - 40, width: 80, height: 80))
    context.restoreGState()

    // The llama, cut off by the inside of the dial.
    let inner = radius - width / 2 - 22
    context.saveGState()
    context.addEllipse(in: CGRect(x: center.x - inner, y: center.y - inner, width: inner * 2, height: inner * 2))
    context.clip()
    let box = CGRect(x: center.x - 240, y: center.y - 262, width: 470, height: 470)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8), blur: 26, color: color(0, 0, 0, 0.40))
    context.addPath(llama(in: box))
    context.setFillColor(wool[0])
    context.fillPath()
    context.restoreGState()
    context.addPath(llama(in: box))
    context.clip()
    context.drawLinearGradient(gradient(wool), start: CGPoint(x: 512, y: box.maxY), end: CGPoint(x: 512, y: box.minY), options: [.drawsAfterEndLocation])
    // Eye and nostril.
    context.setFillColor(night[1])
    context.fillEllipse(in: CGRect(x: box.minX + 0.555 * box.width, y: box.minY + 0.635 * box.height, width: 30, height: 30))
    context.fillEllipse(in: CGRect(x: box.minX + 0.775 * box.width, y: box.minY + 0.61 * box.height, width: 13, height: 13))
    context.restoreGState()
}

func render(pixels: Int) -> Data? {
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.interpolationQuality = .high
    context.scaleBy(x: CGFloat(pixels) / canvas, y: CGFloat(pixels) / canvas)
    draw(in: context)
    guard let image = context.makeImage() else { return nil }
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
}

// MARK: - Export

if CommandLine.arguments.count > 1 {
    try render(pixels: 1024)?.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    exit(0)
}

let fm = FileManager.default
let outURL = URL(fileURLWithPath: outputPath)
try? fm.createDirectory(at: outURL, withIntermediateDirectories: true)

let sizes: [(Int, Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]

var entries: [[String: String]] = []
for (points, scale) in sizes {
    let filename = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try render(pixels: points * scale)?.write(to: outURL.appendingPathComponent(filename))
    entries.append([
        "size": "\(points)x\(points)",
        "idiom": "mac",
        "filename": filename,
        "scale": "\(scale)x"
    ])
}

let contents: [String: Any] = ["images": entries, "info": ["version": 1, "author": "xcode"]]
let data = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try data.write(to: outURL.appendingPathComponent("Contents.json"))

let catalogInfo: [String: Any] = ["info": ["version": 1, "author": "xcode"]]
let catalogData = try JSONSerialization.data(withJSONObject: catalogInfo, options: [.prettyPrinted])
try catalogData.write(to: URL(fileURLWithPath: "Resources/Assets.xcassets/Contents.json"))

print("Icon written: \(entries.count) sizes in \(outputPath)")
