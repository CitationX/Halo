import SwiftUI

/// Original top-down illustrations of Rivian's models (drawn for Halo from their published proportions,
/// not taken from Rivian artwork), shown where the vehicle sits in the bird's-eye view.
/// Drawn in the given rectangle with the front at the top.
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

    var body: some View {
        Canvas { ctx, size in
            draw(&ctx, w: size.width, h: size.height)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // Colours: a dark slate body with soft highlights, smoked glass, amber Halo edge.
    private let paint = Color(red: 0.20, green: 0.24, blue: 0.28)
    private let paintLight = Color(red: 0.32, green: 0.37, blue: 0.42)
    private let glass = Color(red: 0.05, green: 0.07, blue: 0.10)
    private let glassShine = Color.white.opacity(0.10)
    private let lamp = Color(red: 1.0, green: 0.96, blue: 0.86)
    private let tail = Color(red: 0.95, green: 0.18, blue: 0.16)
    private let tire = Color(red: 0.03, green: 0.03, blue: 0.04)

    private func draw(_ ctx: inout GraphicsContext, w: CGFloat, h: CGFloat) {
        func r(_ x: CGFloat, _ y: CGFloat, _ ww: CGFloat, _ hh: CGFloat) -> CGRect {
            CGRect(x: x * w, y: y * h, width: ww * w, height: hh * h)
        }
        let corner = w * (model == .r2 ? 0.30 : 0.24)

        // Tyres peeking out at the four corners (axles from each model's wheelbase).
        let (frontAxle, rearAxle): (CGFloat, CGFloat) = {
            switch model {
            case .r1s: return (0.20, 0.80)
            case .r1t: return (0.18, 0.80)
            case .r2: return (0.19, 0.81)
            }
        }()
        for y in [frontAxle, rearAxle] {
            for x in [-0.035, 0.895] as [CGFloat] {
                ctx.fill(Path(roundedRect: r(x, y - 0.065, 0.14, 0.13), cornerRadius: w * 0.03), with: .color(tire))
            }
        }

        // Mirrors
        for x in [-0.07, 0.93] as [CGFloat] {
            ctx.fill(Path(roundedRect: r(x, 0.285, 0.14, 0.045), cornerRadius: w * 0.02), with: .color(paint))
        }

        // Body: slight taper at the nose
        var body = Path()
        body.addRoundedRect(in: r(0, 0, 1, 1), cornerSize: CGSize(width: corner, height: corner * 1.1), style: .continuous)
        ctx.fill(body, with: .linearGradient(Gradient(colors: [paintLight, paint, paint, paintLight]),
                                             startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: w, y: 0)))

        // Hood crease lines
        var crease = Path()
        crease.move(to: CGPoint(x: w * 0.30, y: h * 0.04)); crease.addLine(to: CGPoint(x: w * 0.27, y: h * 0.17))
        crease.move(to: CGPoint(x: w * 0.70, y: h * 0.04)); crease.addLine(to: CGPoint(x: w * 0.73, y: h * 0.17))
        ctx.stroke(crease, with: .color(.white.opacity(0.08)), lineWidth: max(1, w * 0.01))

        // Front light bar and rear light bar
        ctx.fill(Path(roundedRect: r(0.12, 0.006, 0.76, 0.012), cornerRadius: h * 0.006), with: .color(lamp))
        ctx.fill(Path(roundedRect: r(0.10, 0.982, 0.80, 0.012), cornerRadius: h * 0.006), with: .color(tail))

        switch model {
        case .r1s:
            // Windshield, long roof with rails, rear glass
            ctx.fill(trapezoid(r(0.10, 0.215, 0.80, 0.115), topInset: 0.10), with: .color(glass))
            ctx.fill(Path(roundedRect: r(0.12, 0.33, 0.76, 0.56), cornerRadius: w * 0.08), with: .color(paintLight.opacity(0.55)))
            ctx.fill(Path(roundedRect: r(0.20, 0.36, 0.60, 0.22), cornerRadius: w * 0.06), with: .color(glass.opacity(0.85)))   // sunroof
            for x in [0.14, 0.835] as [CGFloat] {
                ctx.fill(Path(roundedRect: r(x, 0.36, 0.025, 0.48), cornerRadius: w * 0.01), with: .color(.black.opacity(0.45)))
            }
            ctx.fill(trapezoid(r(0.14, 0.885, 0.72, 0.06), topInset: -0.04), with: .color(glass))
        case .r1t:
            // Windshield, short cab roof, rear cab glass, open bed with tailgate
            ctx.fill(trapezoid(r(0.10, 0.20, 0.80, 0.11), topInset: 0.10), with: .color(glass))
            ctx.fill(Path(roundedRect: r(0.12, 0.31, 0.76, 0.25), cornerRadius: w * 0.08), with: .color(paintLight.opacity(0.55)))
            ctx.fill(Path(roundedRect: r(0.20, 0.335, 0.60, 0.13), cornerRadius: w * 0.05), with: .color(glass.opacity(0.85)))
            ctx.fill(Path(roundedRect: r(0.15, 0.555, 0.70, 0.035), cornerRadius: w * 0.02), with: .color(glass))
            // Bed
            let bed = r(0.09, 0.62, 0.82, 0.33)
            ctx.fill(Path(roundedRect: bed, cornerRadius: w * 0.04), with: .color(Color(red: 0.08, green: 0.09, blue: 0.11)))
            ctx.stroke(Path(roundedRect: bed, cornerRadius: w * 0.04), with: .color(.black.opacity(0.6)), lineWidth: max(1, w * 0.015))
            var ribs = Path()
            for x in stride(from: 0.22, through: 0.78, by: 0.14) {
                ribs.move(to: CGPoint(x: w * x, y: h * 0.64)); ribs.addLine(to: CGPoint(x: w * x, y: h * 0.93))
            }
            ctx.stroke(ribs, with: .color(.white.opacity(0.05)), lineWidth: max(1, w * 0.012))
            ctx.fill(Path(roundedRect: r(0.09, 0.95, 0.82, 0.025), cornerRadius: w * 0.01), with: .color(paintLight))   // tailgate
        case .r2:
            // Windshield flowing into a panoramic glass roof, rear glass
            ctx.fill(trapezoid(r(0.11, 0.225, 0.78, 0.11), topInset: 0.12), with: .color(glass))
            ctx.fill(Path(roundedRect: r(0.15, 0.34, 0.70, 0.48), cornerRadius: w * 0.12), with: .color(glass.opacity(0.9)))
            ctx.fill(Path(roundedRect: r(0.15, 0.34, 0.70, 0.48), cornerRadius: w * 0.12), with: .linearGradient(
                Gradient(colors: [glassShine, .clear]), startPoint: CGPoint(x: 0, y: h * 0.34), endPoint: CGPoint(x: w, y: h * 0.8)))
            for x in [0.17, 0.805] as [CGFloat] {
                ctx.fill(Path(roundedRect: r(x, 0.37, 0.025, 0.42), cornerRadius: w * 0.01), with: .color(.black.opacity(0.4)))
            }
            ctx.fill(trapezoid(r(0.16, 0.835, 0.68, 0.07), topInset: -0.05), with: .color(glass))
        }

        // Glass shine on the windshield
        ctx.fill(Path(roundedRect: r(0.22, 0.235, 0.18, 0.02), cornerRadius: h * 0.01), with: .color(glassShine))

        // Halo amber edge
        ctx.stroke(body, with: .color(Color.haloAmber), lineWidth: max(1.5, w * 0.022))
    }

    /// A trapezoid in `rect`; positive inset narrows the top edge, negative narrows the bottom.
    private func trapezoid(_ rect: CGRect, topInset: CGFloat) -> Path {
        let i = abs(topInset) * rect.width
        var p = Path()
        if topInset >= 0 {
            p.move(to: CGPoint(x: rect.minX + i, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX - i, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX - i, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX + i, y: rect.maxY))
        }
        p.closeSubpath()
        return p
    }
}
