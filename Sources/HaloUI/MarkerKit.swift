import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation
import HaloRender

/// The printable calibration kit: a placement guide for the vehicle, then one QR marker per page.
public enum MarkerKit {
    /// The marker's QR modules (true = dark), without the quiet zone. Row 0 is the top.
    public static func modules(_ id: Int) -> [[Bool]] {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(MarkerLayout.payload(id).utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage,
              let cg = CIContext(options: [.useSoftwareRenderer: false]).createCGImage(out, from: out.extent) else { return [] }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 255, count: w * h)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        // Crop the generator's quiet zone: keep the dark modules' bounding box.
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where px[y * w + x] < 128 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= minX else { return [] }
        return (minY...maxY).map { y in (minX...maxX).map { x in px[y * w + x] < 128 } }
    }

    // MARK: PDF

    static let page = CGSize(width: 612, height: 792)   // US Letter, points

    /// Printed QR size. 250 mm keeps codes readable for low cameras a few metres away (tested on
    /// synthetic frames of all three vehicles); 180–200 mm failed for some cameras.
    public static let defaultMarkerMM = 250.0

    /// Writes the kit for one vehicle. `markerMM` is the printed size of each QR symbol. Codes wider than
    /// a Letter page print across two sheets: cut the left sheet on its line and butt it to the right one.
    public static func pdf(vehicle: String, markerMM: Double = defaultMarkerMM) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: page)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle as String: "Halo calibration kit — \(vehicle)"] as CFDictionary)
        else { return Data() }
        ctx.beginPDFPage(nil); guidePage(ctx, vehicle: vehicle, markerMM: markerMM); ctx.endPDFPage()
        for spot in MarkerLayout.spots {
            if markerMM > 195 {
                ctx.beginPDFPage(nil); markerPage(ctx, spot: spot, markerMM: markerMM, half: .left); ctx.endPDFPage()
                ctx.beginPDFPage(nil); markerPage(ctx, spot: spot, markerMM: markerMM, half: .right); ctx.endPDFPage()
            } else {
                ctx.beginPDFPage(nil); markerPage(ctx, spot: spot, markerMM: markerMM, half: .whole); ctx.endPDFPage()
            }
        }
        ctx.closePDF()
        return data as Data
    }

    /// Text at a point (top-left of the text), in a PDF page with the origin at the bottom-left.
    static func text(_ ctx: CGContext, _ s: String, x: CGFloat, top: CGFloat, size: CGFloat, bold: Bool = false,
                     gray: CGFloat = 0, center: Bool = false, width: CGFloat? = nil) {
        let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
        let color = CGColor(gray: gray, alpha: 1)
        let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]
        let str = NSAttributedString(string: s, attributes: attrs)
        let setter = CTFramesetterCreateWithAttributedString(str)
        let w = width ?? (page.width - 2 * x)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: w, height: .greatestFiniteMagnitude), nil)
        let ox = center ? (page.width - fit.width) / 2 : x
        let rect = CGRect(x: ox, y: page.height - top - fit.height, width: center ? fit.width + 1 : w, height: fit.height + 1)
        let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: rect, transform: nil), nil)
        CTFrameDraw(frame, ctx)
    }

    enum Half { case whole, left, right }

    static func markerPage(_ ctx: CGContext, spot: MarkerLayout.Spot, markerMM: Double, half: Half) {
        if half == .whole { return wholeMarkerPage(ctx, spot: spot, markerMM: markerMM) }
        let side = CGFloat(markerMM / 25.4 * 72)
        let mods = modules(spot.id)
        let n = mods.count
        let m = side / CGFloat(n)
        let split = n / 2                          // sheet A: columns 0..<split, sheet B: split..<n
        let margin: CGFloat = 40
        let topY = page.height - margin            // the code fills the sheet's height (PDF y up)
        let left: CGFloat, cols: Range<Int>
        if half == .left { left = page.width - 54 - CGFloat(split) * m; cols = 0..<split }   // cut line near the right edge
        else { left = 54 - CGFloat(split) * m; cols = split..<n }                            // butt line near the left edge
        ctx.setFillColor(gray: 0, alpha: 1)
        for (r, row) in mods.enumerated() {
            for c in cols where row[c] {
                ctx.fill(CGRect(x: left + CGFloat(c) * m, y: topY - CGFloat(r + 1) * m, width: m + 0.01, height: m + 0.01))
            }
        }
        // Cut / butt line exactly at the split, past the code at both ends.
        let cutX = left + CGFloat(split) * m
        ctx.setStrokeColor(gray: 0, alpha: 1); ctx.setLineWidth(0.6)
        ctx.setLineDash(phase: 0, lengths: [5, 3])
        ctx.move(to: CGPoint(x: cutX, y: page.height - 14)); ctx.addLine(to: CGPoint(x: cutX, y: 14)); ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])

        // Text column beside the code.
        let colX: CGFloat = half == .left ? 30 : 54 + CGFloat(n - split) * m + 16
        let colW: CGFloat = half == .left ? (page.width - 54 - CGFloat(split) * m) - 46 : page.width - colX - 24
        // Arrow toward the front of the vehicle.
        let ax = colX + 22, ay = page.height - 46
        ctx.move(to: CGPoint(x: ax, y: ay)); ctx.addLine(to: CGPoint(x: ax - 16, y: ay - 26)); ctx.addLine(to: CGPoint(x: ax + 16, y: ay - 26)); ctx.fillPath()
        ctx.fill(CGRect(x: ax - 5, y: ay - 70, width: 10, height: 46))
        text(ctx, "FRONT OF\nVEHICLE", x: colX + 46, top: 52, size: 11, bold: true, width: colW - 46)
        text(ctx, "Marker \(spot.id)", x: colX, top: 140, size: 26, bold: true, width: colW)
        text(ctx, spot.name, x: colX, top: 176, size: 13, bold: true, width: colW)
        text(ctx, half == .left ? "Sheet A (left half)" : "Sheet B (right half)", x: colX, top: 214, size: 12, gray: 0.3, width: colW)
        text(ctx, half == .left ? "✂︎ Cut along the dashed line, through the code." : "Butt sheet A's cut edge against the dashed line, squares continuing straight across. Tape the back.",
             x: colX, top: 250, size: 10, bold: true, width: colW)
        text(ctx, "Place: " + spot.how + ".", x: colX, top: 340, size: 10, width: colW)
        text(ctx, "Measure to the centre of the whole code. Arrow points to the front of the vehicle.", x: colX, top: 430, size: 9, gray: 0.35, width: colW)
        text(ctx, "Check: the whole code measures \(Int(markerMM)) mm across. If not, print at 100% / Actual size.", x: colX, top: 500, size: 9, gray: 0.35, width: colW)
        text(ctx, "Halo calibration", x: colX, top: page.height - 40, size: 8, gray: 0.55, width: colW)
    }

    /// A code that fits one sheet (up to ~195 mm).
    static func wholeMarkerPage(_ ctx: CGContext, spot: MarkerLayout.Spot, markerMM: Double) {
        let side = CGFloat(markerMM / 25.4 * 72)
        let mods = modules(spot.id)
        let m = side / CGFloat(mods.count)
        let left = (page.width - side) / 2
        let topY = page.height - 150
        ctx.setFillColor(gray: 0, alpha: 1)
        let ax = page.width / 2, ay = page.height - 24
        ctx.move(to: CGPoint(x: ax, y: ay)); ctx.addLine(to: CGPoint(x: ax - 16, y: ay - 26)); ctx.addLine(to: CGPoint(x: ax + 16, y: ay - 26)); ctx.fillPath()
        ctx.fill(CGRect(x: ax - 5, y: ay - 56, width: 10, height: 32))
        text(ctx, "FRONT OF VEHICLE", x: ax + 28, top: 30, size: 12, bold: true, width: 200)
        text(ctx, "Marker \(spot.id)  ·  \(spot.name)", x: 36, top: 92, size: 18, bold: true, center: true)
        for (r, row) in mods.enumerated() {
            for (c, dark) in row.enumerated() where dark {
                ctx.fill(CGRect(x: left + CGFloat(c) * m, y: topY - CGFloat(r + 1) * m, width: m + 0.01, height: m + 0.01))
            }
        }
        let below = page.height - topY + side + 24
        text(ctx, spot.how, x: 50, top: below, size: 13, bold: true, center: true, width: page.width - 100)
        text(ctx, "Measure to the centre of the QR code. Keep the arrow pointing to the front of the vehicle.",
             x: 50, top: below + 30, size: 9.5, gray: 0.35, center: true, width: page.width - 100)
        text(ctx, "Check: the QR code should measure \(Int(markerMM)) mm across. If not, print at 100% / Actual size.",
             x: 50, top: below + 46, size: 9.5, gray: 0.35, center: true, width: page.width - 100)
    }

    static func guidePage(_ ctx: CGContext, vehicle: String, markerMM: Double) {
        let b = MarkerLayout.box[vehicle] ?? MarkerLayout.box["R1S"]!
        let L = b.length, S = b.halfWidth
        let bodyHalf: Double = vehicle == "R2" ? 0.952 : 1.0035
        text(ctx, "Halo camera calibration — \(vehicle)", x: 36, top: 30, size: 22, bold: true, center: true)
        text(ctx, "Top-down view. Markers are not to scale.", x: 36, top: 58, size: 10, gray: 0.45, center: true)

        // Diagram, metres -> points.
        let scale: CGFloat = 36, cx = page.width / 2, cy: CGFloat = page.height - 250
        func P(_ x: Double, _ z: Double) -> CGPoint { CGPoint(x: cx + CGFloat(x) * scale, y: cy + CGFloat(z) * scale) }
        ctx.setFillColor(gray: 0.92, alpha: 1); ctx.setStrokeColor(gray: 0.25, alpha: 1); ctx.setLineWidth(1.5)
        let body = CGRect(x: P(-bodyHalf, 0).x, y: P(0, -L / 2 + 0.02).y, width: CGFloat(2 * bodyHalf) * scale, height: CGFloat(L - 0.04) * scale)
        ctx.addPath(CGPath(roundedRect: body, cornerWidth: 10, cornerHeight: 10, transform: nil)); ctx.drawPath(using: .fillStroke)
        ctx.setStrokeColor(red: 0.9, green: 0.55, blue: 0.08, alpha: 1); ctx.setLineWidth(2)
        ctx.stroke(CGRect(x: P(-S, 0).x, y: P(0, -L / 2).y, width: CGFloat(2 * S) * scale, height: CGFloat(L) * scale))
        ctx.setFillColor(gray: 0.25, alpha: 1)
        let tip = P(0, L / 2 - 0.35)
        ctx.move(to: tip); ctx.addLine(to: CGPoint(x: tip.x - 9, y: tip.y - 14)); ctx.addLine(to: CGPoint(x: tip.x + 9, y: tip.y - 14)); ctx.fillPath()
        text(ctx, vehicle, x: 0, top: page.height - cy - 8, size: 13, bold: true, gray: 0.3, center: true)
        let orange: CGFloat = 0.4
        text(ctx, "FRONT line", x: P(S, L / 2).x + 6, top: page.height - P(S, L / 2).y - 12, size: 8, gray: orange, width: 80)
        text(ctx, "REAR line", x: P(S, -L / 2).x + 6, top: page.height - P(S, -L / 2).y, size: 8, gray: orange, width: 80)
        text(ctx, "LEFT line", x: P(-S, 0).x - 46, top: page.height - P(-S, 0).y + 14, size: 8, gray: orange, width: 44)
        text(ctx, "RIGHT line", x: P(S, 0).x + 4, top: page.height - P(S, 0).y + 14, size: 8, gray: orange, width: 50)
        let pos = MarkerLayout.positions(vehicle: vehicle)
        ctx.setFillColor(gray: 0, alpha: 1)
        for spot in MarkerLayout.spots {
            let p = P(pos[spot.id]!.x, pos[spot.id]!.y)
            ctx.fill(CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
            text(ctx, "\(spot.id)", x: p.x + 6, top: page.height - p.y - 6, size: 9, bold: true, width: 30)
        }

        var lines = [
            "1. Park on flat, level ground with about 2.5 m of space all around. Daylight or bright, even light.",
            "2. Tape the box: FRONT and REAR lines square across the vehicle, touching the bumpers (stand a box",
            "    against the bumper to find the spot on the ground). LEFT and RIGHT lines touching the outside of",
            "    the front and rear tyres. Wheels straight.",
            "3. Tape each marker flat, arrow pointing to the FRONT, at the distance printed on its page:",
        ]
        lines += MarkerLayout.spots.map { "      \($0.id). \($0.name): \($0.how)" }
        lines += [
            "4. Measure the box: FRONT line to REAR line, and LEFT line to RIGHT line. Write both down.",
            "5. With nobody walking around, save a clip (keep the vehicle still for at least 10 seconds).",
            "6. Open the drive in Halo on a Mac: Window › Camera Calibration. Pick the clip, enter your two",
            "    measurements, and choose Find Markers & Solve.",
            "   Each QR code must print at \(Int(markerMM)) mm across\(markerMM > 195 ? " (two sheets taped together)" : ""). Measure one and enter it if it differs.",
        ]
        var y: CGFloat = page.height - cy + CGFloat(L / 2 + 2.0) * scale + 10
        for l in lines { text(ctx, l, x: 40, top: y, size: 8.6, width: page.width - 70); y += 12.5 }
    }
}
