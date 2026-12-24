import SwiftUI

/// Original top-down illustrations of Rivian's models, drawn for Halo from their published proportions
/// (not Rivian artwork), shown where the vehicle sits in the bird's-eye view.
/// Drawn in the given rectangle with the front at the top. The rectangle is the vehicle's footprint;
/// mirrors and the ground shadow reach slightly outside it.
struct VehicleTopView: View {
    enum Model { case r1s, r1t, r2 }
    let model: Model

    init(vehicleID: String) {
        switch vehicleID {
        case "R1T": model = .r1t
        case "R2": model = .r2
        default: model = .r1s
        }
    }

    init(model: Model) { self.model = model }

    var body: some View {
        Canvas { ctx, size in
            VehicleDrawing(model: model, w: size.width, h: size.height).draw(in: &ctx)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The drawing itself, in normalised coordinates: x 0…1 across, y 0 (front) … 1 (rear).
private struct VehicleDrawing {
    let model: VehicleTopView.Model
    let w: CGFloat
    let h: CGFloat

    // Layout per model (fractions of length)
    private var frontAxle: CGFloat { model == .r1t ? 0.18 : (model == .r2 ? 0.19 : 0.20) }
    private var rearAxle: CGFloat { model == .r2 ? 0.81 : 0.80 }
    private var cowl: CGFloat { model == .r1t ? 0.225 : (model == .r2 ? 0.25 : 0.245) }        // windshield base
    private var roofFront: CGFloat { model == .r1t ? 0.335 : (model == .r2 ? 0.37 : 0.36) }    // windshield top
    private var roofRear: CGFloat { model == .r1t ? 0.53 : (model == .r2 ? 0.85 : 0.86) }      // rear glass top
    private var tailGlass: CGFloat { model == .r1t ? 0.565 : (model == .r2 ? 0.91 : 0.925) }   // rear glass bottom
    private var noseRound: CGFloat { model == .r2 ? 0.085 : 0.06 }

    // Paint: dark graphite metallic
    private let paintDark = Color(red: 0.10, green: 0.11, blue: 0.13)
    private let paintMid = Color(red: 0.24, green: 0.26, blue: 0.29)
    private let paintLight = Color(red: 0.42, green: 0.45, blue: 0.49)
    private let trim = Color(red: 0.05, green: 0.055, blue: 0.065)

    func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }

    /// Half width of the body (fraction of width) at length position y.
    func halfWidth(_ y: CGFloat) -> CGFloat {
        var hw: CGFloat = 0.485
        hw += 0.012 * exp(-pow((y - frontAxle) / 0.12, 2))    // front fender flare
        hw += 0.012 * exp(-pow((y - rearAxle) / 0.12, 2))     // rear fender flare
        // Round the nose and tail
        func cap(_ t: CGFloat) -> CGFloat { let u = min(max(t, 0), 1); return sqrt(1 - (1 - u) * (1 - u)) }
        let front = cap(y / noseRound), rear = cap((1 - y) / 0.05)
        return hw * (0.78 + 0.22 * min(front, rear))
    }

    /// Outline from a half-width function, sampled densely (smooth enough at any size).
    func outline(inset: CGFloat = 0, from y0: CGFloat = 0, to y1: CGFloat = 1, halfWidth hwf: ((CGFloat) -> CGFloat)? = nil) -> Path {
        let f = hwf ?? { halfWidth($0) - inset }
        let n = 90
        var p = Path()
        for i in 0...n {
            let y = y0 + (y1 - y0) * CGFloat(i) / CGFloat(n)
            let pt = P(0.5 + f(y), y)
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        for i in stride(from: n, through: 0, by: -1) {
            let y = y0 + (y1 - y0) * CGFloat(i) / CGFloat(n)
            p.addLine(to: P(0.5 - f(y), y))
        }
        p.closeSubpath()
        return p
    }

    /// Half width of the glasshouse (cabin) at y: narrower than the body, tapering into the windshield.
    func cabinHalfWidth(_ y: CGFloat) -> CGFloat {
        let base = halfWidth(y) - 0.115
        let tFront = min(max((y - cowl) / (roofFront - cowl), 0), 1)    // windshield narrows to the top
        return base - 0.03 * (1 - tFront)
    }

    func draw(in ctx: inout GraphicsContext) {
        let body = outline()

        // Ground shadow
        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: w * 0.06))
            let s = outline(halfWidth: { halfWidth($0) + 0.04 })
            layer.fill(s.applying(CGAffineTransform(translationX: 0, y: h * 0.008)), with: .color(.black.opacity(0.75)))
        }

        tires(&ctx)
        mirrors(&ctx)

        // Paint, shaded across the width like a curved surface
        ctx.fill(body, with: .linearGradient(
            Gradient(stops: [
                .init(color: paintDark, location: 0),
                .init(color: paintMid, location: 0.07),
                .init(color: paintLight, location: 0.30),
                .init(color: paintLight.opacity(0.95), location: 0.5),
                .init(color: paintLight, location: 0.70),
                .init(color: paintMid, location: 0.93),
                .init(color: paintDark, location: 1),
            ]), startPoint: P(0, 0), endPoint: P(1, 0)))
        // Darker toward the nose and tail where the body curves down
        ctx.fill(body, with: .linearGradient(
            Gradient(stops: [
                .init(color: .black.opacity(0.45), location: 0),
                .init(color: .clear, location: 0.07),
                .init(color: .clear, location: 0.94),
                .init(color: .black.opacity(0.5), location: 1),
            ]), startPoint: P(0, 0), endPoint: P(0, 1)))

        // Soft reflections along the hood and roof
        ctx.drawLayer { layer in
            layer.clip(to: body)
            layer.addFilter(.blur(radius: w * 0.05))
            layer.fill(Path(ellipseIn: CGRect(x: w * 0.34, y: h * 0.03, width: w * 0.32, height: h * (cowl - 0.05))),
                       with: .color(.white.opacity(0.16)))
        }

        hood(&ctx)
        cabin(&ctx)
        if model == .r1t { bed(&ctx) } else { tail(&ctx) }
        lights(&ctx)

        // Body edge: a thin dark rim so the shape reads against the road
        ctx.stroke(body, with: .color(.black.opacity(0.55)), lineWidth: max(1, w * 0.012))
    }

    /// Tire treads peeking out past the body at the four corners, as seen from above.
    private func tires(_ ctx: inout GraphicsContext) {
        let tireLen: CGFloat = 0.14, tireW: CGFloat = 0.13
        for axle in [frontAxle, rearAxle] {
            for side in [-1.0, 1.0] as [CGFloat] {
                let xOuter = 0.5 + side * (halfWidth(axle) + 0.015)
                let x0 = side > 0 ? xOuter - tireW : xOuter
                let r = CGRect(x: w * x0, y: h * (axle - tireLen / 2), width: w * tireW, height: h * tireLen)
                let tire = Path(roundedRect: r, cornerRadius: w * 0.03, style: .continuous)
                ctx.fill(tire, with: .linearGradient(
                    Gradient(colors: [Color(white: 0.04), Color(white: 0.13), Color(white: 0.04)]),
                    startPoint: P(0.5, axle - tireLen / 2), endPoint: P(0.5, axle + tireLen / 2)))
                // Tread blocks on the visible edge
                ctx.drawLayer { layer in
                    layer.clip(to: tire)
                    var tread = Path()
                    for i in 0..<9 {
                        let y = axle - tireLen / 2 + tireLen * (CGFloat(i) + 0.5) / 9
                        tread.move(to: P(x0, y)); tread.addLine(to: P(x0 + tireW, y))
                    }
                    layer.stroke(tread, with: .color(.white.opacity(0.07)), lineWidth: max(0.5, h * 0.004))
                }
            }
        }
    }

    private func mirrors(_ ctx: inout GraphicsContext) {
        let y = cowl + 0.03
        for side in [-1.0, 1.0] as [CGFloat] {
            let x0 = 0.5 + side * (halfWidth(y) - 0.04)
            var m = Path()
            m.move(to: P(x0, y - 0.012))
            m.addCurve(to: P(x0 + side * 0.17, y + 0.004), control1: P(x0 + side * 0.08, y - 0.03), control2: P(x0 + side * 0.17, y - 0.018))
            m.addCurve(to: P(x0, y + 0.022), control1: P(x0 + side * 0.17, y + 0.024), control2: P(x0 + side * 0.07, y + 0.026))
            m.closeSubpath()
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: w * 0.02))
                layer.fill(m.applying(CGAffineTransform(translationX: 0, y: h * 0.006)), with: .color(.black.opacity(0.5)))
            }
            ctx.fill(m, with: .linearGradient(Gradient(colors: [paintLight, paintMid, paintDark]),
                                              startPoint: P(x0, y - 0.02), endPoint: P(x0 + side * 0.17, y + 0.02)))
            ctx.stroke(m, with: .color(.black.opacity(0.5)), lineWidth: max(0.5, w * 0.006))
        }
    }

    private func hood(_ ctx: inout GraphicsContext) {
        // Two soft character lines running back from the nose
        for side in [-1.0, 1.0] as [CGFloat] {
            var l = Path()
            l.move(to: P(0.5 + side * 0.20, 0.035))
            l.addQuadCurve(to: P(0.5 + side * 0.26, cowl - 0.02), control: P(0.5 + side * 0.25, cowl * 0.5))
            ctx.stroke(l, with: .color(.black.opacity(0.22)), lineWidth: max(0.7, w * 0.008))
            ctx.stroke(l.applying(CGAffineTransform(translationX: -side * w * 0.008, y: 0)),
                       with: .color(.white.opacity(0.10)), lineWidth: max(0.5, w * 0.006))
        }
        // Cowl / wiper strip at the base of the windshield
        let cw = cabinHalfWidth(cowl) + 0.03
        var c = Path()
        c.move(to: P(0.5 - cw, cowl - 0.004))
        c.addQuadCurve(to: P(0.5 + cw, cowl - 0.004), control: P(0.5, cowl + 0.008))
        c.addLine(to: P(0.5 + cw, cowl + 0.010))
        c.addQuadCurve(to: P(0.5 - cw, cowl + 0.010), control: P(0.5, cowl + 0.022))
        c.closeSubpath()
        ctx.fill(c, with: .color(trim))
    }

    private func glassFill(_ path: Path, top: CGFloat, bottom: CGFloat, _ ctx: inout GraphicsContext) {
        ctx.fill(path, with: .linearGradient(
            Gradient(colors: [Color(red: 0.16, green: 0.20, blue: 0.25), Color(red: 0.04, green: 0.05, blue: 0.07)]),
            startPoint: P(0.5, top), endPoint: P(0.5, bottom)))
        // Sky glare: a soft diagonal streak
        ctx.drawLayer { layer in
            layer.clip(to: path)
            layer.addFilter(.blur(radius: w * 0.03))
            var streak = Path()
            streak.move(to: P(0.18, bottom))
            streak.addLine(to: P(0.42, top))
            streak.addLine(to: P(0.56, top))
            streak.addLine(to: P(0.32, bottom))
            streak.closeSubpath()
            layer.fill(streak, with: .color(.white.opacity(0.13)))
        }
        ctx.stroke(path, with: .color(.black.opacity(0.6)), lineWidth: max(0.7, w * 0.008))
    }

    private func cabin(_ ctx: inout GraphicsContext) {
        // Side windows: dark strips where the glass leans in (seen from above)
        let sideGlass = outline(from: cowl + 0.01, to: tailGlass - 0.01, halfWidth: { cabinHalfWidth($0) + 0.028 })
        ctx.fill(sideGlass, with: .color(Color(red: 0.05, green: 0.06, blue: 0.08)))

        // Windshield
        let wb = cabinHalfWidth(cowl + 0.012) + 0.025, wt = cabinHalfWidth(roofFront)
        var ws = Path()
        ws.move(to: P(0.5 - wb, cowl + 0.012))
        ws.addQuadCurve(to: P(0.5 + wb, cowl + 0.012), control: P(0.5, cowl + 0.028))
        ws.addLine(to: P(0.5 + wt, roofFront))
        ws.addQuadCurve(to: P(0.5 - wt, roofFront), control: P(0.5, roofFront + 0.012))
        ws.closeSubpath()
        glassFill(ws, top: cowl, bottom: roofFront, &ctx)

        // Roof
        let roof = outline(from: roofFront + 0.004, to: roofRear, halfWidth: { cabinHalfWidth($0) })
        ctx.fill(roof, with: .linearGradient(
            Gradient(stops: [
                .init(color: paintMid, location: 0), .init(color: paintLight, location: 0.25),
                .init(color: paintLight, location: 0.75), .init(color: paintMid, location: 1),
            ]), startPoint: P(0.5 - cabinHalfWidth(0.5), 0), endPoint: P(0.5 + cabinHalfWidth(0.5), 0)))
        ctx.drawLayer { layer in
            layer.clip(to: roof)
            layer.addFilter(.blur(radius: w * 0.04))
            layer.fill(Path(ellipseIn: CGRect(x: w * 0.36, y: h * (roofFront + 0.02), width: w * 0.28, height: h * (roofRear - roofFront) * 0.8)),
                       with: .color(.white.opacity(0.14)))
        }
        ctx.stroke(roof, with: .color(.black.opacity(0.35)), lineWidth: max(0.6, w * 0.006))

        switch model {
        case .r1s:
            // Two glass panels: a large one over the front two rows, a smaller one over the third row
            let split = roofFront + (roofRear - roofFront) * 0.66
            let big = outline(from: roofFront + 0.012, to: split - 0.012, halfWidth: { cabinHalfWidth($0) - 0.04 })
            glassFill(big, top: roofFront, bottom: split, &ctx)
            let small = outline(from: split + 0.012, to: roofRear - 0.02, halfWidth: { cabinHalfWidth($0) - 0.05 })
            glassFill(small, top: split, bottom: roofRear, &ctx)
            rails(&ctx, from: roofFront + 0.03, to: roofRear - 0.03)
        case .r1t:
            let sr = Path(roundedRect: CGRect(x: w * 0.30, y: h * (roofFront + 0.02), width: w * 0.40, height: h * 0.10),
                          cornerRadius: w * 0.05, style: .continuous)
            glassFill(sr, top: roofFront + 0.02, bottom: roofFront + 0.12, &ctx)
        case .r2:
            // Panoramic glass roof
            let pano = outline(from: roofFront + 0.012, to: roofRear - 0.02, halfWidth: { cabinHalfWidth($0) - 0.035 })
            glassFill(pano, top: roofFront, bottom: roofRear, &ctx)
            rails(&ctx, from: roofFront + 0.04, to: roofRear - 0.05)
        }

        // Rear glass
        let rb = cabinHalfWidth(tailGlass) - 0.01, rt = cabinHalfWidth(roofRear) - 0.005
        var rg = Path()
        rg.move(to: P(0.5 - rt, roofRear + 0.004))
        rg.addQuadCurve(to: P(0.5 + rt, roofRear + 0.004), control: P(0.5, roofRear + 0.012))
        rg.addLine(to: P(0.5 + rb, tailGlass))
        rg.addQuadCurve(to: P(0.5 - rb, tailGlass), control: P(0.5, tailGlass + 0.006))
        rg.closeSubpath()
        glassFill(rg, top: roofRear, bottom: tailGlass, &ctx)

        // Door shut lines along the sills
        let doors: [CGFloat] = model == .r1t ? [0.43] : (model == .r2 ? [0.52] : [0.47, 0.66])
        for y in doors {
            for side in [-1.0, 1.0] as [CGFloat] {
                var l = Path()
                let xo = 0.5 + side * halfWidth(y), xi = 0.5 + side * (cabinHalfWidth(y) + 0.05)
                l.move(to: P(xo - side * 0.01, y)); l.addLine(to: P(xi, y))
                ctx.stroke(l, with: .color(.black.opacity(0.45)), lineWidth: max(0.6, w * 0.006))
            }
        }
    }

    private func rails(_ ctx: inout GraphicsContext, from y0: CGFloat, to y1: CGFloat) {
        for side in [-1.0, 1.0] as [CGFloat] {
            let x = 0.5 + side * (cabinHalfWidth((y0 + y1) / 2) - 0.03)
            let r = Path(roundedRect: CGRect(x: w * (x - 0.014), y: h * y0, width: w * 0.028, height: h * (y1 - y0)),
                         cornerRadius: w * 0.014)
            ctx.fill(r, with: .color(trim))
            ctx.stroke(r, with: .color(.white.opacity(0.10)), lineWidth: max(0.5, w * 0.004))
        }
    }

    private func tail(_ ctx: inout GraphicsContext) {
        // Rear deck below the glass, with a small spoiler lip shadow
        var lip = Path()
        let hw = cabinHalfWidth(tailGlass) + 0.02
        lip.move(to: P(0.5 - hw, tailGlass + 0.008))
        lip.addQuadCurve(to: P(0.5 + hw, tailGlass + 0.008), control: P(0.5, tailGlass + 0.018))
        ctx.stroke(lip, with: .color(.black.opacity(0.35)), lineWidth: max(0.8, w * 0.01))
    }

    private func bed(_ ctx: inout GraphicsContext) {
        let bedTop: CGFloat = 0.605, bedBottom: CGFloat = 0.955
        // Seam between cab and bed (the gear tunnel sits under it)
        var seam = Path()
        seam.move(to: P(0.5 - halfWidth(0.585) + 0.01, 0.585)); seam.addLine(to: P(0.5 + halfWidth(0.585) - 0.01, 0.585))
        ctx.stroke(seam, with: .color(.black.opacity(0.5)), lineWidth: max(0.8, w * 0.008))

        // Bed floor with liner ribs, shaded darker toward the walls
        let floor = outline(from: bedTop, to: bedBottom, halfWidth: { halfWidth($0) - 0.085 })
        ctx.fill(floor, with: .color(Color(red: 0.07, green: 0.075, blue: 0.085)))
        ctx.drawLayer { layer in
            layer.clip(to: floor)
            var ribs = Path()
            for x in stride(from: 0.24, through: 0.77, by: 0.075) {
                ribs.move(to: P(x, bedTop + 0.01)); ribs.addLine(to: P(x, bedBottom - 0.01))
            }
            layer.stroke(ribs, with: .color(.white.opacity(0.06)), lineWidth: max(1, w * 0.02))
            layer.stroke(ribs.applying(CGAffineTransform(translationX: w * 0.012, y: 0)), with: .color(.black.opacity(0.4)),
                         lineWidth: max(0.5, w * 0.006))
            // Inner shadow along the bed walls
            layer.addFilter(.blur(radius: w * 0.03))
            layer.stroke(floor, with: .color(.black.opacity(0.8)), lineWidth: w * 0.08)
        }
        ctx.stroke(floor, with: .color(.black.opacity(0.7)), lineWidth: max(0.8, w * 0.01))

        // Tailgate top edge
        var gate = Path()
        let gw = halfWidth(bedBottom + 0.015) - 0.07
        gate.addRoundedRect(in: CGRect(x: w * (0.5 - gw), y: h * (bedBottom + 0.004), width: w * gw * 2, height: h * 0.02),
                            cornerSize: CGSize(width: w * 0.02, height: w * 0.02))
        ctx.fill(gate, with: .linearGradient(Gradient(colors: [paintLight, paintMid]), startPoint: P(0.5, bedBottom), endPoint: P(0.5, bedBottom + 0.025)))
        ctx.stroke(gate, with: .color(.black.opacity(0.5)), lineWidth: max(0.5, w * 0.006))
    }

    private func lights(_ ctx: inout GraphicsContext) {
        // Front light bar with a soft glow
        let fw = halfWidth(0.012) - 0.06
        let front = Path(roundedRect: CGRect(x: w * (0.5 - fw), y: h * 0.006, width: w * fw * 2, height: h * 0.007), cornerRadius: h * 0.0035)
        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: w * 0.025))
            layer.fill(front, with: .color(Color(red: 1, green: 0.97, blue: 0.9).opacity(0.9)))
        }
        ctx.fill(front, with: .color(Color(red: 1, green: 0.98, blue: 0.94)))
        // Rear light bar
        let rw = halfWidth(0.99) - 0.05
        let rear = Path(roundedRect: CGRect(x: w * (0.5 - rw), y: h * 0.986, width: w * rw * 2, height: h * 0.007), cornerRadius: h * 0.0035)
        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: w * 0.025))
            layer.fill(rear, with: .color(Color(red: 1, green: 0.12, blue: 0.1).opacity(0.85)))
        }
        ctx.fill(rear, with: .color(Color(red: 0.95, green: 0.15, blue: 0.13)))
    }
}
