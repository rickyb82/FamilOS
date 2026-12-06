import Foundation
import CoreGraphics

/// Framing is expressed relative to the circular viewport, independent of screen size.
struct CoverFraming: Codable, Equatable {
    var zoom: Double = 1
    var rotation: Double = 0
    var offsetX: Double = 0
    var offsetY: Double = 0

    func constrained(image: CGSize) -> CoverFraming {
        guard image.width > 0, image.height > 0 else { return CoverFraming() }
        var result = self
        result.zoom = zoom.isFinite ? min(8, max(1, zoom)) : 1
        result.rotation = rotation.isFinite ? rotation.truncatingRemainder(dividingBy: 360) : 0
        if result.rotation > 180 { result.rotation -= 360 }
        if result.rotation < -180 { result.rotation += 360 }
        let angle = result.rotation * .pi / 180
        let c = cos(angle), s = sin(angle)
        // The aperture is circular, so rotation does not change its required cover.
        let scale = result.zoom / min(image.width, image.height)
        let limitX = max(0, (image.width * scale - 1) / 2)
        let limitY = max(0, (image.height * scale - 1) / 2)
        let x = offsetX.isFinite ? offsetX : 0, y = offsetY.isFinite ? offsetY : 0
        let localX = min(limitX, max(-limitX, c * x + s * y))
        let localY = min(limitY, max(-limitY, -s * x + c * y))
        result.offsetX = c * localX - s * localY
        result.offsetY = s * localX + c * localY
        return result
    }

    func drawnSize(image: CGSize, diameter: CGFloat) -> CGSize {
        let scale = diameter / min(image.width, image.height) * constrained(image: image).zoom
        return CGSize(width: image.width * scale, height: image.height * scale)
    }
}

enum CoverRaster {
    // Wire codes from the captured transfer: black, white, yellow, red.
    static let palette: [(Int, Int, Int)] = [(0, 0, 0), (255, 255, 255), (255, 255, 0), (255, 0, 0)]

    // Conversion anchors inferred from an original SN3G-31-V200 reference
    // transfer. These are working-space values, not screen-preview RGB inks.
    static let printWorkingColours: [(Int, Int, Int)] = [(25, 32, 20), (268, 245, 236), (217, 204, 87), (207, 58, 61)]

    private typealias Vector = SIMD3<Double>
    private static let printHull = printWorkingColours.map { Vector(Double($0.0), Double($0.1), Double($0.2)) }
    private static func dot(_ a: Vector, _ b: Vector) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
    /// Green-source projection onto the black/white/yellow face. The original
    /// reference uses no red pixels in these areas; admitting red introduces a
    /// yellow/orange cast after diffusion, even when its RGB distance is small.
    private static func projectToPrintGamut(_ p: Vector) -> Vector {
        let a = printHull[0]
        var best = a, distance = dot(p - a, p - a)
        func consider(_ candidate: Vector) {
            let d = dot(p - candidate, p - candidate)
            if d < distance { best = candidate; distance = d }
        }
        for i in 0..<3 {
            for j in (i + 1)..<3 {
                let start = printHull[i], edge = printHull[j] - start
                consider(start + min(1, max(0, dot(p - start, edge) / dot(edge, edge))) * edge)
            }
        }
        let edge1 = printHull[1] - a, edge2 = printHull[2] - a
        let d00 = dot(edge1, edge1), d01 = dot(edge1, edge2), d11 = dot(edge2, edge2)
        let d20 = dot(p - a, edge1), d21 = dot(p - a, edge2), denom = d00 * d11 - d01 * d01
        let x = (d11 * d20 - d01 * d21) / denom, y = (d00 * d21 - d01 * d20) / denom
        if x >= 0 && y >= 0 && x + y <= 1 { consider(a + x * edge1 + y * edge2) }
        return best
    }

    static func mappedGreen(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
        let strength = min(1, max(0, (rgb.y - max(rgb.x, rgb.z) - 8) / 24))
        guard strength > 0 else { return rgb }
        // Reference-derived green compensation is restricted to green hues;
        // skin, red/yellow artwork and neutral source pixels keep their input.
        let target = projectToPrintGamut(rgb * Vector(0.91, 0.91, 0.88))
        return rgb + (target - rgb) * strength
    }

    /// Serpentine Floyd–Steinberg diffuses RGB error, preserving local average
    /// colour instead of replacing an entire skin/shadow region with a flat ink.
    static func codes(rgba: [UInt8], width: Int, height: Int, flipRows: Bool = false, dither: Bool = false, inks: [(Int, Int, Int)] = palette, preservePaper: Bool = false, projectGreens: Bool = false) -> [UInt8] {
        precondition(width > 0 && height > 0 && rgba.count == width * height * 4)
        var output = [UInt8](repeating: 1, count: width * height)
        var current = [Double](repeating: 0, count: (width + 2) * 3)
        var next = current
        for y in 0..<height {
            let direction = y.isMultiple(of: 2) ? 1 : -1
            for step in 0..<width {
                let x = direction == 1 ? step : width - 1 - step
                let sy = flipRows ? height - 1 - y : y
                let input = (sy * width + x) * 4, error = (x + 1) * 3
                if preservePaper && rgba[input] >= 248 && rgba[input + 1] >= 248 && rgba[input + 2] >= 248 {
                    output[y * width + x] = 1
                    continue
                }
                let isGreenSource = projectGreens && Int(rgba[input + 1]) > max(Int(rgba[input]), Int(rgba[input + 2])) + 8
                var source = SIMD3(Double(rgba[input]), Double(rgba[input + 1]), Double(rgba[input + 2]))
                if projectGreens { source = mappedGreen(source) }
                let value = (0..<3).map { min(255, max(0, source[$0] + current[error + $0])) }
                var best = 0, distance = Double.infinity
                for (index, color) in inks.enumerated() {
                    if isGreenSource && index == 3 { continue }
                    let dr = value[0] - Double(color.0), dg = value[1] - Double(color.1), db = value[2] - Double(color.2)
                    let candidate = dr * dr + dg * dg + db * db
                    if candidate < distance { distance = candidate; best = index }
                }
                output[y * width + x] = UInt8(best)
                guard dither else { continue }
                let ink = inks[best], components = [ink.0, ink.1, ink.2]
                for channel in 0..<3 {
                    let residual = value[channel] - Double(components[channel])
                    if x + direction >= 0 && x + direction < width {
                        current[error + direction * 3 + channel] += residual * 7 / 16
                    }
                    if y + 1 < height {
                        if x - direction >= 0 && x - direction < width { next[error - direction * 3 + channel] += residual * 3 / 16 }
                        next[error + channel] += residual * 5 / 16
                        if x + direction >= 0 && x + direction < width { next[error + direction * 3 + channel] += residual / 16 }
                    }
                }
            }
            current = next
            next = [Double](repeating: 0, count: (width + 2) * 3)
        }
        return output
    }

    static func wire(codes: [UInt8], width: Int, height: Int) -> Data {
        precondition(width.isMultiple(of: 4) && codes.count == width * height && codes.allSatisfy { $0 < 4 })
        var output = Data(capacity: width * height / 4)
        for y in (0..<height).reversed() {
            for x in stride(from: 0, to: width, by: 4) {
                let offset = y * width + x
                output.append((codes[offset] << 6) | (codes[offset + 1] << 4) | (codes[offset + 2] << 2) | codes[offset + 3])
            }
        }
        return output
    }
}
