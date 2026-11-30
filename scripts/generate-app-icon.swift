#!/usr/bin/env swift
// Generates a reproducible 1024x1024 Liquid Glass Terracotta macOS Squircle icon.
import AppKit
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: generate-app-icon.swift <output.png>\n", stderr)
    exit(2)
}

let outputPath = CommandLine.arguments[1]
let size = 1024
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: size,
    pixelsHigh: size,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// Apple standard Dock margin squircle (824x824 centered inside 1024x1024)
let box = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: box, cornerWidth: 186, cornerHeight: 186, transform: nil)

// Ambient drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -20), blur: 36, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.28))
ctx.addPath(squircle)
ctx.setFillColor(CGColor(red: 0.76, green: 0.34, blue: 0.17, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

// Warm Terracotta gradient fill
ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()

let colors = [
    CGColor(red: 0.91, green: 0.49, blue: 0.31, alpha: 1), // #E87D4F
    CGColor(red: 0.76, green: 0.34, blue: 0.17, alpha: 1), // #C2572C
    CGColor(red: 0.54, green: 0.20, blue: 0.09, alpha: 1), // #8A3317
] as CFArray
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 0.52, 1.0])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

// Top subtle specular highlight sheen
let sheenColors = [
    CGColor(red: 1, green: 1, blue: 1, alpha: 0.26),
    CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
] as CFArray
let sheenGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sheenColors, locations: [0.0, 1.0])!
ctx.drawRadialGradient(
    sheenGrad,
    startCenter: CGPoint(x: 512, y: 880),
    startRadius: 30,
    endCenter: CGPoint(x: 512, y: 650),
    endRadius: 520,
    options: []
)

// Inner glass console plate (frosted warm ivory)
let plate = CGRect(x: 244, y: 274, width: 536, height: 476)
let platePath = CGPath(roundedRect: plate, cornerWidth: 88, cornerHeight: 88, transform: nil)
ctx.setFillColor(CGColor(red: 1.0, green: 0.97, blue: 0.94, alpha: 0.20))
ctx.addPath(platePath)
ctx.fillPath()
ctx.setStrokeColor(CGColor(red: 1.0, green: 0.97, blue: 0.94, alpha: 0.52))
ctx.setLineWidth(14)
ctx.addPath(platePath)
ctx.strokePath()

// Crisp white `>_` terminal glyph inside glass plate
ctx.setStrokeColor(CGColor(red: 1.0, green: 0.99, blue: 0.97, alpha: 0.96))
ctx.setLineWidth(48)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)

// Chevron `>`
ctx.beginPath()
ctx.move(to: CGPoint(x: 356, y: 604))
ctx.addLine(to: CGPoint(x: 492, y: 512))
ctx.addLine(to: CGPoint(x: 356, y: 420))
ctx.strokePath()

// Cursor `_`
ctx.beginPath()
ctx.move(to: CGPoint(x: 542, y: 420))
ctx.addLine(to: CGPoint(x: 682, y: 420))
ctx.strokePath()

// Inner glass rim
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.24))
ctx.setLineWidth(6)
ctx.addPath(squircle)
ctx.strokePath()

ctx.restoreGState()
NSGraphicsContext.restoreGraphicsState()

let png = rep.representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: outputPath))
print("Generated icon: \(outputPath)")
