import AppKit
import CoreGraphics
import SwiftUI

let side = 1024
let S = CGFloat(side)
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: side,
    height: side,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: cs,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { fatalError() }

ctx.interpolationQuality = .high
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// Apple macOS 标准安全留白：1024 画布内居中 824×824 连续圆角超椭圆（Squircle）
let margin: CGFloat = 100
let tileSize = S - margin * 2
let tileRect = CGRect(x: margin, y: margin, width: tileSize, height: tileSize)
let tileRadius = tileSize * 0.2237
let squircle = Path(roundedRect: tileRect, cornerRadius: tileRadius, style: .continuous).cgPath

// ── 外部柔和环境投影
ctx.saveGState()
ctx.setShadow(
    offset: CGSize(width: 0, height: -22),
    blur: 36,
    color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.32)
)
ctx.addPath(squircle)
ctx.setFillColor(CGColor(red: 0.11, green: 0.115, blue: 0.125, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

// ── 裁剪到连续圆角方片内
ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()

// 中性苹果钛金属 / 深空石墨底色（无蓝紫渐变）
let bgGrad = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(red: 0.225, green: 0.232, blue: 0.248, alpha: 1),
        CGColor(red: 0.125, green: 0.130, blue: 0.142, alpha: 1),
        CGColor(red: 0.082, green: 0.086, blue: 0.095, alpha: 1),
    ] as CFArray,
    locations: [0.0, 0.52, 1.0]
)!
ctx.drawLinearGradient(
    bgGrad,
    start: CGPoint(x: S * 0.5, y: tileRect.maxY),
    end: CGPoint(x: S * 0.5, y: tileRect.minY),
    options: []
)

// 顶部自然天光漫反射（液态玻璃受光层）
let topGlow = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.20),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.04),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.45, 1.0]
)!
ctx.drawRadialGradient(
    topGlow,
    startCenter: CGPoint(x: S * 0.5, y: tileRect.maxY + 40),
    startRadius: 20,
    endCenter: CGPoint(x: S * 0.5, y: tileRect.maxY - 120),
    endRadius: tileSize * 0.72,
    options: []
)

// 中心极柔和的雷达景深底环
let center = CGPoint(x: S * 0.5, y: S * 0.5)
for (r, a): (CGFloat, CGFloat) in [(272, 0.065), (192, 0.085)] {
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: a))
    ctx.setLineWidth(3.5)
    ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
}

// ── 圆润对称的近场信号弧（全圆端帽、零尖角，呼应菜单栏图标与距离场）
ctx.setLineCap(.round)
ctx.setLineJoin(.round)

func drawWaveArc(radius: CGFloat, halfDeg: CGFloat, width: CGFloat, alpha: CGFloat) {
    let startR = -halfDeg * .pi / 180
    let endR = halfDeg * .pi / 180
    let startL = (180 - halfDeg) * .pi / 180
    let endL = (180 + halfDeg) * .pi / 180

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -10),
        blur: 22,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.34)
    )
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: alpha))
    ctx.setLineWidth(width)
    ctx.addArc(center: center, radius: radius, startAngle: startR, endAngle: endR, clockwise: false)
    ctx.strokePath()
    ctx.addArc(center: center, radius: radius, startAngle: startL, endAngle: endL, clockwise: false)
    ctx.strokePath()
    ctx.restoreGState()
}

drawWaveArc(radius: 256, halfDeg: 40, width: 44, alpha: 0.52)
drawWaveArc(radius: 170, halfDeg: 38, width: 46, alpha: 0.84)

// ── 中央圆润液态玻璃光球
let orbRadius: CGFloat = 70
let orbRect = CGRect(x: center.x - orbRadius, y: center.y - orbRadius,
                     width: orbRadius * 2, height: orbRadius * 2)
ctx.saveGState()
ctx.setShadow(
    offset: CGSize(width: 0, height: -12),
    blur: 26,
    color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.38)
)
ctx.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 1))
ctx.fillEllipse(in: orbRect)
ctx.restoreGState()

// 光球柔和立体高光
ctx.saveGState()
ctx.addEllipse(in: orbRect)
ctx.clip()
let orbGrad = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
        CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1.0),
        CGColor(red: 0.85, green: 0.87, blue: 0.90, alpha: 1.0),
    ] as CFArray,
    locations: [0.0, 0.45, 1.0]
)!
ctx.drawRadialGradient(
    orbGrad,
    startCenter: CGPoint(x: center.x - 16, y: center.y + 22),
    startRadius: 0,
    endCenter: center,
    endRadius: orbRadius,
    options: [.drawsAfterEndLocation]
)
ctx.restoreGState()

// ── 外框镜面玻璃内描边（上亮下柔）
ctx.saveGState()
let borderPath = Path(
    roundedRect: tileRect.insetBy(dx: 2.5, dy: 2.5),
    cornerRadius: tileRadius - 2.5,
    style: .continuous
).cgPath
ctx.addPath(borderPath)
ctx.setLineWidth(5)
ctx.replacePathWithStrokedPath()
ctx.clip()
let rimGrad = CGGradient(
    colorsSpace: cs,
    colors: [
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.42),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.08),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.18),
    ] as CFArray,
    locations: [0.0, 0.55, 1.0]
)!
ctx.drawLinearGradient(
    rimGrad,
    start: CGPoint(x: tileRect.minX, y: tileRect.maxY),
    end: CGPoint(x: tileRect.maxX, y: tileRect.minY),
    options: []
)
ctx.restoreGState()

ctx.restoreGState()

guard let img = ctx.makeImage() else { fatalError() }
let rep = NSBitmapImageRep(cgImage: img)
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print("ok")
