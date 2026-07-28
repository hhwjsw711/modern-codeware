import AppKit
import CoreGraphics
let u = URL(fileURLWithPath: "slack.png")
guard let d = try? Data(contentsOf: u), let p = CGDataProvider(data: d as CFData),
      let cg = CGImage(pngDataProviderSource: p, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent) else { fatalError("decode") }
let w = cg.width, h = cg.height
var px = [UInt8](repeating: 0, count: w*h*4)
px.withUnsafeMutableBytes { buf in
  let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
    bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
  ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
}
var opaque = 0, transparent = 0, partial = 0
var nonBlackOpaque = 0
for i in stride(from: 0, to: px.count, by: 4) {
  let a = px[i+3]
  if a == 0 { transparent += 1 }
  else if a == 255 {
    opaque += 1
    if px[i] > 20 || px[i+1] > 20 || px[i+2] > 20 { nonBlackOpaque += 1 }
  } else { partial += 1 }
}
print("size \(w)x\(h)  total \(w*h)")
print("transparent \(transparent)  opaque \(opaque)  partial \(partial)")
print("opaque pixels that are NOT black: \(nonBlackOpaque)  <- should be ~0")
print("opaque fraction: \(String(format: "%.3f", Double(opaque)/Double(w*h)))")
