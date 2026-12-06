import Foundation
import CoreGraphics

func require(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}
func flat(_ color: (Int, Int, Int), width: Int = 128, height: Int = 128) -> [UInt8] {
    Array(repeating: [UInt8(color.0), UInt8(color.1), UInt8(color.2), 255], count: width * height).flatMap { $0 }
}
func average(_ codes: [UInt8]) -> [Double] {
    var sum = [Double](repeating: 0, count: 3)
    for code in codes { let c = CoverRaster.palette[Int(code)]; sum[0] += Double(c.0); sum[1] += Double(c.1); sum[2] += Double(c.2) }
    return sum.map { $0 / Double(codes.count) }
}
for (index, color) in CoverRaster.palette.enumerated() {
    require(Set(CoverRaster.codes(rgba: flat(color), width: 128, height: 128)) == [UInt8(index)], "Exact ink changed")
}
for color in [(244, 171, 137), (141, 92, 61), (128, 128, 128), (245, 232, 186)] {
    let data = flat(color), target = [Double(color.0), Double(color.1), Double(color.2)]
    let dithered = CoverRaster.codes(rgba: data, width: 128, height: 128, dither: true)
    let result = average(dithered), previous = average(CoverRaster.codes(rgba: data, width: 128, height: 128, dither: false))
    let error = zip(result, target).map { abs($0 - $1) }.reduce(0, +)
    let prior = zip(previous, target).map { abs($0 - $1) }.reduce(0, +)
    require(error < 12 && error < prior * 0.15, "Local average colour lost: \(result) / \(target)")
    require(Set(dithered).count > 1, "Tone posterized instead of dithered")
}
require(Set(CoverRaster.codes(rgba: flat((244, 171, 137)), width: 128, height: 128)).count == 1, "Default conversion added unwanted dots")
for (ink, code) in [((25, 32, 20), UInt8(0)), ((217, 204, 87), UInt8(2)), ((207, 58, 61), UInt8(3)), ((255, 255, 255), UInt8(1))] {
    require(Set(CoverRaster.codes(rgba: flat(ink), width: 128, height: 128, dither: true, inks: CoverRaster.printWorkingColours, preservePaper: true)) == [code], "Print conversion anchor changed")
}
var paper = flat((255, 255, 255), width: 128, height: 128)
for y in 0..<128 { for x in 0..<32 { let i = (y * 128 + x) * 4; paper[i] = 207; paper[i+1] = 58; paper[i+2] = 61 } }
let paperCodes = CoverRaster.codes(rgba: paper, width: 128, height: 128, dither: true, inks: CoverRaster.printWorkingColours, preservePaper: true)
for y in 0..<128 { for x in 32..<128 { require(paperCodes[y * 128 + x] == 1, "Error diffusion coloured clean source paper") } }
let ordered: [UInt8] = [0, 1, 2, 3, 3, 2, 1, 0]
// Green garments must not gain red/orange pixels or the excessive yellow of
// the previous profile. Neutral tones, skin and red artwork retain conversion.
for color in [(244, 171, 137), (141, 92, 61), (128, 128, 128), (245, 232, 186), (207, 58, 61)] {
    let input = flat(color)
    let before = CoverRaster.codes(rgba: input, width: 128, height: 128, dither: true, inks: CoverRaster.printWorkingColours, preservePaper: true)
    let after = CoverRaster.codes(rgba: input, width: 128, height: 128, dither: true, inks: CoverRaster.printWorkingColours, preservePaper: true, projectGreens: true)
    require(before == after, "Green compensation changed non-green source colours")
}
for color in [(60, 115, 74), (30, 90, 40), (95, 145, 100)] {
    let input = flat(color)
    let before = CoverRaster.codes(rgba: input, width: 128, height: 128, dither: true, inks: CoverRaster.printWorkingColours, preservePaper: true)
    let after = CoverRaster.codes(rgba: input, width: 128, height: 128, dither: true, inks: CoverRaster.printWorkingColours, preservePaper: true, projectGreens: true)
    require(!after.contains(3), "Green source acquired red pixels")
    require(after.filter { $0 == 2 }.count < before.filter { $0 == 2 }.count, "Green garment retained excessive yellow")
    require(after.contains(0) && after.contains(1), "Green shadow detail collapsed")
}
require(CoverRaster.wire(codes: ordered, width: 4, height: 2) == Data([0xE4, 0x1B]), "Wire code order changed")
let generated = (0..<160000).map { UInt8(($0 * 31 + $0 / 400) % 4) }
let wire = CoverRaster.wire(codes: generated, width: 400, height: 400)
require(wire.count == 40000, "Display payload length changed")
for y in 0..<400 { for x in 0..<400 {
    let byte = wire[(399 - y) * 100 + x / 4]
    require(((byte >> (6 - (x % 4) * 2)) & 3) == generated[y * 400 + x], "Preview and transmitted pixel disagree")
} }
// Even after free rotation and extreme dragging, the entire circular aperture
// remains covered. Sampling its circumference checks the limiting geometry.
for size in [CGSize(width: 300, height: 1100), CGSize(width: 900, height: 200), CGSize(width: 400, height: 400)] {
    for rotation in stride(from: -180.0, through: 180.0, by: 7) {
        for zoom in [1.0, 1.4, 8.0] {
            let crop = CoverFraming(zoom: zoom, rotation: rotation, offsetX: 12, offsetY: -8).constrained(image: size)
            let drawn = crop.drawnSize(image: size, diameter: 1)
            let angle = crop.rotation * .pi / 180, c = cos(angle), s = sin(angle)
            for degree in 0..<360 {
                let a = Double(degree) * .pi / 180
                let x = cos(a) / 2 - crop.offsetX, y = sin(a) / 2 - crop.offsetY
                require(abs(c * x + s * y) <= drawn.width / 2 + 1e-9, "Uncovered aperture horizontally")
                require(abs(-s * x + c * y) <= drawn.height / 2 + 1e-9, "Uncovered aperture vertically")
            }
        }
    }
}
require(CoverFraming(rotation: 270).constrained(image: CGSize(width: 400, height: 400)).rotation == -90, "Quarter-turn slider escaped its range")
let frame = CoverFraming(zoom: 2.6, rotation: 37, offsetX: 0.1, offsetY: -0.2)
let restored = try JSONDecoder().decode(CoverFraming.self, from: JSONEncoder().encode(frame))
require(restored == frame, "Framing persistence changed")
print("PASS: palette identity, skin/shadow averages, green compensation, wire pixel equivalence, circular coverage, framing persistence")
