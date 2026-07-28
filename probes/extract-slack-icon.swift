import AppKit
import CoreGraphics

// Isolate the Slack mark from its white app-icon plate.
//
// The plate is desaturated; the mark is saturated. So saturation alone
// separates them. Raw RGBA byte access rather than NSBitmapImageRep.colorAt /
// setColor, which are slow and emit colorspace warnings per pixel.
let src = URL(fileURLWithPath: "out.iconset/icon_512x512@2x.png")
guard let data = try? Data(contentsOf: src),
      let provider = CGDataProvider(data: data as CFData),
      let cg = CGImage(pngDataProviderSource: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
else { fatalError("decode failed") }

let w = cg.width, h = cg.height
var px = [UInt8](repeating: 0, count: w * h * 4)
guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8,
                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
else { fatalError("context") }
ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

var kept = 0
var minX = w, minY = h, maxX = 0, maxY = 0
for y in 0..<h {
    for x in 0..<w {
        let i = (y * w + x) * 4
        let a = px[i + 3]
        if a < 128 { px[i+3] = 0; continue }
        let r = Int(px[i]), g = Int(px[i+1]), b = Int(px[i+2])
        let mx = max(r, g, b), mn = min(r, g, b)
        let sat = mx == 0 ? 0.0 : Double(mx - mn) / Double(mx)
        if sat < 0.18 {
            px[i+3] = 0                       // plate -> transparent
        } else {
            px[i] = 0; px[i+1] = 0; px[i+2] = 0   // template reads alpha only
            kept += 1
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
    }
}
print("kept fraction: \(String(format: "%.3f", Double(kept) / Double(w*h)))")
print("mark bounds: \(maxX-minX+1)x\(maxY-minY+1) in \(w)x\(h)")

guard let outCG = ctx.makeImage() else { fatalError("makeImage") }

// Crop square around the mark, then scale to something sane for a 17pt glyph.
let side = max(maxX-minX+1, maxY-minY+1)
let cropRect = CGRect(x: minX - (side - (maxX-minX+1))/2,
                      y: minY - (side - (maxY-minY+1))/2,
                      width: side, height: side)
guard let cropped = outCG.cropping(to: cropRect) else { fatalError("crop") }

let target = 256
guard let outCtx = CGContext(data: nil, width: target, height: target, bitsPerComponent: 8,
                             bytesPerRow: target * 4, space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
else { fatalError("outCtx") }
outCtx.interpolationQuality = .high
outCtx.draw(cropped, in: CGRect(x: 0, y: 0, width: target, height: target))
guard let final = outCtx.makeImage() else { fatalError("final") }

let rep = NSBitmapImageRep(cgImage: final)
guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("encode") }
try png.write(to: URL(fileURLWithPath: "slack.png"))
print("wrote slack.png — \(png.count) bytes, \(target)x\(target)")
