#!/usr/bin/env swift
// SPDX-License-Identifier: GPL-2.0-or-later
// Draws the app icon: a ">_" prompt on a deep teal-to-navy gradient, 1024x1024,
// opaque (App Store icons may not have alpha).
//
//   swift Scripts/make-icon.swift App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
import AppKit
import CoreGraphics
import CoreText
import Foundation

let size = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"
let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fatalError("context") }

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, 1])!
}

// Background: diagonal gradient.
let gradient = CGGradient(colorsSpace: space, colors: [rgb(0x0F3B47), rgb(0x0B1626), rgb(0x080B14)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(size)), end: CGPoint(x: CGFloat(size), y: 0), options: [])

// A soft glow behind the glyphs.
let glow = CGGradient(colorsSpace: space, colors: [rgb(0x7FDBCA).copy(alpha: 0.22)!, rgb(0x7FDBCA).copy(alpha: 0)!] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 470, y: 520), startRadius: 0, endCenter: CGPoint(x: 470, y: 520), endRadius: 520, options: [])

// ">" chevron, stroked.
ctx.setStrokeColor(rgb(0x7FDBCA))
ctx.setLineWidth(92)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.move(to: CGPoint(x: 250, y: 712))
ctx.addLine(to: CGPoint(x: 478, y: 512))
ctx.addLine(to: CGPoint(x: 250, y: 312))
ctx.strokePath()

// "_" cursor block.
ctx.setFillColor(rgb(0xE8F6F3))
let cursor = CGPath(roundedRect: CGRect(x: 540, y: 270, width: 250, height: 84), cornerWidth: 30, cornerHeight: 30, transform: nil)
ctx.addPath(cursor)
ctx.fillPath()

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("png") }
try png.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
