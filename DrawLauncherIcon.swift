// SPDX-License-Identifier: MIT

import AppKit
import CoreGraphics
import Foundation

func color(_ rgb: UInt32) -> CGColor {
    CGColor(red: CGFloat((rgb >> 16) & 255) / 255,
            green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}

func render(size: Int) -> Data? {
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)

    func rounded(_ rect: CGRect, radius: CGFloat, ink: UInt32) {
        context.setFillColor(color(ink))
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius,
                               transform: nil))
        context.fillPath()
    }

    rounded(CGRect(x: 80, y: 80, width: 864, height: 864), radius: 190, ink: 0x474751)
    rounded(CGRect(x: 101, y: 101, width: 822, height: 822), radius: 172, ink: 0x24242B)

    rounded(CGRect(x: 211, y: 365, width: 602, height: 274), radius: 137, ink: 0x18181D)
    rounded(CGRect(x: 211, y: 385, width: 602, height: 274), radius: 137, ink: 0xF5F0EC)
    rounded(CGRect(x: 310, y: 502, width: 115, height: 40), radius: 20, ink: 0x514D56)
    context.setFillColor(color(0xFF884D))
    context.fillEllipse(in: CGRect(x: 568, y: 412, width: 220, height: 220))
    context.setLineWidth(26)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setStrokeColor(color(0x24242B))
    context.move(to: CGPoint(x: 632, y: 520))
    context.addLine(to: CGPoint(x: 669, y: 483))
    context.addLine(to: CGPoint(x: 727, y: 559))
    context.strokePath()

    guard let image = context.makeImage() else { return nil }
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
}

guard CommandLine.arguments.count == 2 else { exit(2) }
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for deviceScale in [1, 2] {
        let name = "icon_\(points)x\(points)\(deviceScale == 2 ? "@2x" : "").png"
        guard let png = render(size: points * deviceScale) else { exit(1) }
        try png.write(to: directory.appendingPathComponent(name))
    }
}
