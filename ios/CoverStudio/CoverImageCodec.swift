import UIKit
import CryptoKit

/// Device-specific image pipeline derived from an observed 400 x 400 transfer.
/// LZO1X literal blocks are valid without linking or copying the original SDK.
enum CoverImageCodec {
    static let width = 400
    static let height = 400
    static let palette: [(Int, Int, Int)] = [(0, 0, 0), (255, 255, 255), (255, 220, 0), (220, 30, 35)]
    struct Prepared {
        let preview: UIImage
        let sourcePreview: UIImage
        let wire: Data
        let commands: [Data]
    }
    enum Failure: Error { case invalidImage, bitmap, template, blockSize }

    static func prepare(_ image: UIImage, margin: Int, flipExtractedRows: Bool, template: [Data], fitInsideCircle: Bool = true, artworkScale: CGFloat = 1) throws -> Prepared {
        guard image.size.width > 0, image.size.height > 0 else { throw Failure.invalidImage }
        let inset = CGFloat(max(0, min(40, margin)))
        let available = CGFloat(width) - inset * 2
        // An ordinary rectangular photo fits wholly inside the circular aperture.
        // Already circular artwork and the byte-exact reference use square fitting.
        let fitScale = fitInsideCircle
            ? available / hypot(image.size.width, image.size.height)
            : min(available / image.size.width, available / image.size.height)
        // The bundled circular artwork has its own white border. Enlarge only
        // that known asset; imported rectangular photos keep their whole image.
        let scale = fitScale * artworkScale
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let normalized = UIGraphicsImageRenderer(size: CGSize(width: CGFloat(width), height: CGFloat(height)), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            image.draw(in: CGRect(x: (CGFloat(width) - size.width) / 2, y: (CGFloat(height) - size.height) / 2, width: size.width, height: size.height))
        }
        guard let source = normalized.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw Failure.bitmap }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            return true
        }
        guard drawn else { throw Failure.bitmap }
        var codes = [UInt8](repeating: 1, count: width * height)
        for y in 0..<height {
            let sy = flipExtractedRows ? height - 1 - y : y
            for x in 0..<width {
                let offset = (sy * width + x) * 4
                let r = Int(rgba[offset]), g = Int(rgba[offset + 1]), b = Int(rgba[offset + 2])
                var best = 0, distance = Int.max
                for (index, color) in palette.enumerated() {
                    let dr = r - color.0, dg = g - color.1, db = b - color.2
                    let value = dr * dr + dg * dg + db * db
                    if value < distance { distance = value; best = index }
                }
                codes[y * width + x] = UInt8(best)
            }
        }
        var wire = Data(capacity: width * height / 4)
        for y in (0..<height).reversed() {
            for x in stride(from: 0, to: width, by: 4) {
                let offset = y * width + x
                wire.append((codes[offset] << 6) | (codes[offset + 1] << 4) | (codes[offset + 2] << 2) | codes[offset + 3])
            }
        }
        var rgbBytes = [UInt8](repeating: 0, count: width * height * 3)
        for (index, value) in codes.enumerated() {
            let color = palette[Int(value)]
            rgbBytes[index * 3] = UInt8(color.0)
            rgbBytes[index * 3 + 1] = UInt8(color.1)
            rgbBytes[index * 3 + 2] = UInt8(color.2)
        }
        let rgb = Data(rgbBytes)
        guard let provider = CGDataProvider(data: rgb as CFData), let preview = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: width * 3, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw Failure.bitmap }
        return Prepared(preview: UIImage(cgImage: preview), sourcePreview: normalized, wire: wire, commands: try requests(wire: wire, template: template))
    }

    static func literalLZO(_ raw: Data) throws -> Data {
        guard raw.count == 2000 else { throw Failure.blockSize }
        // LZO1X initial extended literal run: 18 + 7 * 255 + 197 = 2000.
        var output = Data([0])
        output.append(contentsOf: repeatElement(UInt8(0), count: 7))
        output.append(197)
        output.append(raw)
        output.append(contentsOf: [0x11, 0, 0])
        return output
    }

    private static func requests(wire: Data, template: [Data]) throws -> [Data] {
        guard wire.count == 40000, template.count == 28 else { throw Failure.template }
        var commands = Array(template.prefix(6))
        for number in 1...21 {
            // The observed app sends 20 image blocks and repeats the final data at index 21.
            let block = min(number, 20) - 1
            let compressed = try literalLZO(wire.subdata(in: (block * 2000)..<((block + 1) * 2000)))
            var payload = Data([0, 0x4A, 0x09, 0x02, UInt8(number >> 8), UInt8(number & 255)])
            payload.append(compressed)
            var apdu = Data([0x80, 0x4A, 0, 0, 0, UInt8(payload.count >> 8), UInt8(payload.count & 255)])
            apdu.append(payload)
            guard apdu.count <= 2048, NFCShape.isImageRequest(apdu) else { throw Failure.template }
            commands.append(apdu)
        }
        commands.append(template[27])
        return commands
    }

    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private enum NFCShape {
        static func isImageRequest(_ value: Data) -> Bool { value.count >= 7 && value.prefix(4) == Data([0x80, 0x4A, 0, 0]) }
    }
}
