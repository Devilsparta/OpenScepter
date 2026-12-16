#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output-iconset-dir>\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fm = FileManager.default
try? fm.removeItem(at: iconsetURL)
try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

func drawOpenScepterIcon(pixelSize: Int) -> CGImage? {
    let s = CGFloat(pixelSize)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // macOS Big Sur / Sonoma icon canvas inset (~80% safe squircle area)
    let pad = s * 0.095
    let boxRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let cornerRadius = boxRect.width * 0.228
    let squircle = CGPath(roundedRect: boxRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Subtle soft drop shadow under the icon tile
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.04,
        color: CGColor(srgbRed: 0.72, green: 0.26, blue: 0.0, alpha: 0.28)
    )
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.48, blue: 0.08, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle for rich warm-orange gradient background (#FF8C38 -> #FF6B0A)
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let bgColors = [
        CGColor(srgbRed: 1.0, green: 140.0 / 255.0, blue: 56.0 / 255.0, alpha: 1.0), // #FF8C38
        CGColor(srgbRed: 1.0, green: 121.0 / 255.0, blue: 27.0 / 255.0, alpha: 1.0), // #FF791B
        CGColor(srgbRed: 1.0, green: 107.0 / 255.0, blue: 10.0 / 255.0, alpha: 1.0)  // #FF6B0A
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.52, 1.0]) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: boxRect.midX, y: boxRect.maxY),
            end: CGPoint(x: boxRect.midX, y: boxRect.minY),
            options: []
        )
    }

    // Soft top radial highlight glow
    let sheenColors = [
        CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.28),
        CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.0)
    ] as CFArray
    if let radial = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            radial,
            startCenter: CGPoint(x: boxRect.midX, y: boxRect.maxY * 0.92),
            startRadius: 0,
            endCenter: CGPoint(x: boxRect.midX, y: boxRect.maxY * 0.84),
            endRadius: boxRect.width * 0.65,
            options: []
        )
    }

    // Inner hairline highlight border
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.30))
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()
    ctx.restoreGState()

    // Subtle top micro-antenna stem & glowing white-porcelain tip
    let antennaStemW = max(1.5, boxRect.width * 0.048)
    let antennaStemH = boxRect.height * 0.095
    let antennaY = boxRect.minY + boxRect.height * 0.725
    let stemRect = CGRect(
        x: boxRect.midX - antennaStemW / 2,
        y: antennaY,
        width: antennaStemW,
        height: antennaStemH
    )
    let stemPath = CGPath(roundedRect: stemRect, cornerWidth: antennaStemW / 2, cornerHeight: antennaStemW / 2, transform: nil)
    ctx.addPath(stemPath)
    ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.96, blue: 0.92, alpha: 0.92))
    ctx.fillPath()

    let tipDiameter = max(2.5, boxRect.width * 0.115)
    let tipRect = CGRect(
        x: boxRect.midX - tipDiameter / 2,
        y: antennaY + antennaStemH - tipDiameter * 0.35,
        width: tipDiameter,
        height: tipDiameter
    )
    ctx.saveGState()
    ctx.setShadow(
        offset: .zero,
        blur: s * 0.025,
        color: CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.75)
    )
    ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.99, blue: 0.97, alpha: 1.0))
    ctx.fillEllipse(in: tipRect)
    ctx.restoreGState()

    // Deep obsidian rounded visor (#161618 -> #242428)
    let visorW = boxRect.width * 0.74
    let visorH = boxRect.height * 0.45
    let visorRect = CGRect(
        x: boxRect.midX - visorW / 2,
        y: boxRect.midY - visorH / 2 - boxRect.height * 0.035,
        width: visorW,
        height: visorH
    )
    let visorCorner = visorH * 0.34
    let visorPath = CGPath(roundedRect: visorRect, cornerWidth: visorCorner, cornerHeight: visorCorner, transform: nil)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.012),
        blur: s * 0.03,
        color: CGColor(srgbRed: 0.42, green: 0.14, blue: 0.0, alpha: 0.36)
    )
    ctx.addPath(visorPath)
    ctx.setFillColor(CGColor(srgbRed: 0.10, green: 0.10, blue: 0.11, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(visorPath)
    ctx.clip()
    let visorGradColors = [
        CGColor(srgbRed: 0.17, green: 0.17, blue: 0.19, alpha: 1.0),
        CGColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1.0)
    ] as CFArray
    if let vGrad = CGGradient(colorsSpace: colorSpace, colors: visorGradColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            vGrad,
            start: CGPoint(x: visorRect.midX, y: visorRect.maxY),
            end: CGPoint(x: visorRect.midX, y: visorRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // Dual glowing white-porcelain pixel eyes inside visor
    let eyeW = visorW * 0.175
    let eyeH = visorH * 0.44
    let eyeSpacing = visorW * 0.20
    let eyeCorner = max(1.0, eyeW * 0.28)
    let leftEyeRect = CGRect(
        x: visorRect.midX - eyeSpacing / 2 - eyeW,
        y: visorRect.midY - eyeH / 2,
        width: eyeW,
        height: eyeH
    )
    let rightEyeRect = CGRect(
        x: visorRect.midX + eyeSpacing / 2,
        y: visorRect.midY - eyeH / 2,
        width: eyeW,
        height: eyeH
    )

    ctx.saveGState()
    ctx.setShadow(
        offset: .zero,
        blur: s * 0.032,
        color: CGColor(srgbRed: 1.0, green: 0.96, blue: 0.88, alpha: 0.82)
    )
    ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.992, blue: 0.972, alpha: 1.0))
    ctx.addPath(CGPath(roundedRect: leftEyeRect, cornerWidth: eyeCorner, cornerHeight: eyeCorner, transform: nil))
    ctx.addPath(CGPath(roundedRect: rightEyeRect, cornerWidth: eyeCorner, cornerHeight: eyeCorner, transform: nil))
    ctx.fillPath()
    ctx.restoreGState()

    return ctx.makeImage()
}

let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in sizes {
    guard let cgImage = drawOpenScepterIcon(pixelSize: px) else {
        fputs("Failed to render \(filename)\n", stderr)
        exit(1)
    }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    rep.size = NSSize(width: px, height: px)
    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fputs("Failed to encode PNG for \(filename)\n", stderr)
        exit(1)
    }
    let outURL = iconsetURL.appendingPathComponent(filename)
    try pngData.write(to: outURL)
}

print("Generated iconset at \(iconsetURL.path)")
