import AppKit
import CoreGraphics

// Isolate the Slack mark from its white app-icon plate.
//
// The plate is desaturated, the mark is saturated — so saturation is the
// separator. Rather than a hard threshold (which erodes the anti-aliased edge
// where the mark blends into white), alpha is derived FROM saturation, so edge
// pixels keep partial coverage and the glyph stays smooth.
//
// Memory note: `CGContext(data: &array)` is undefined behaviour — the pointer
// need not remain valid, and makeImage() can read stale bytes. The buffer is
// therefore only touched inside withUnsafeMutableBytes, mutated as a plain
// array afterwards, and handed to CGImage via an owned Data copy.

let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    | CGBitmapInfo.byteOrder32Big.rawValue

let src = URL(fileURLWithPath: "out.iconset/icon_512x512@2x.png")
guard let data = try? Data(contentsOf: src),
      let provider = CGDataProvider(data: data as CFData),
      let cg = CGImage(pngDataProviderSource: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
else { fatalError("decode failed") }

let w = cg.width, h = cg.height
var px = [UInt8](repeating: 0, count: w * h * 4)
px.withUnsafeMutableBytes { buf in
    guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h,
                              bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: bitmapInfo) else { fatalError("context") }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
}

// Saturation-derived coverage: fully saturated -> opaque, white -> clear.
let satForFull = 0.35
var minX = w, minY = h, maxX = 0, maxY = 0
var solid = 0
for y in 0..<h {
    for x in 0..<w {
        let i = (y * w + x) * 4
        let a0 = Double(px[i + 3]) / 255.0
        let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
        let mx = max(r, g, b), mn = min(r, g, b)
        let sat = mx == 0 ? 0 : Double(mx - mn) / Double(mx)
        let cov = min(1.0, sat / satForFull) * a0
        let a = UInt8((cov * 255).rounded())
        // Premultiplied black: RGB must be <= alpha, and 0 satisfies that.
        px[i] = 0; px[i + 1] = 0; px[i + 2] = 0; px[i + 3] = a
        if a > 128 {
            solid += 1
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
    }
}
print("solid fraction: \(String(format: "%.3f", Double(solid) / Double(w * h)))")
print("mark bounds: \(maxX - minX + 1)x\(maxY - minY + 1) in \(w)x\(h)")

// Owned copy — the CGImage keeps this alive, unlike a raw array pointer.
let owned = Data(px)
guard let outProvider = CGDataProvider(data: owned as CFData),
      let isolated = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                            provider: outProvider, decode: nil,
                            shouldInterpolate: true, intent: .defaultIntent)
else { fatalError("compose failed") }

let side = max(maxX - minX + 1, maxY - minY + 1)
let crop = CGRect(x: minX - (side - (maxX - minX + 1)) / 2,
                  y: minY - (side - (maxY - minY + 1)) / 2,
                  width: side, height: side)
guard let cropped = isolated.cropping(to: crop) else { fatalError("crop failed") }

let target = 256
guard let outCtx = CGContext(data: nil, width: target, height: target,
                             bitsPerComponent: 8, bytesPerRow: target * 4,
                             space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: bitmapInfo) else { fatalError("outCtx") }
outCtx.interpolationQuality = .high
outCtx.clear(CGRect(x: 0, y: 0, width: target, height: target))
outCtx.draw(cropped, in: CGRect(x: 0, y: 0, width: target, height: target))
guard let final = outCtx.makeImage() else { fatalError("final") }

guard let png = NSBitmapImageRep(cgImage: final).representation(using: .png, properties: [:])
else { fatalError("encode failed") }
try png.write(to: URL(fileURLWithPath: "slack.png"))
print("wrote slack.png — \(png.count) bytes, \(target)x\(target)")
