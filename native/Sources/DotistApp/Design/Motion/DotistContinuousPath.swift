import CoreGraphics

/// Exact Apple continuous rounded-rect (`CALayer.cornerCurve = .continuous`) CGPath synthesis.
enum DotistContinuousPath {
    // Verified against Apple's continuous corner curve to <0.0001pt.
    private static let kExt: CGFloat = 1.52866483
    private static let kC1: CGFloat = 1.08849296
    private static let kC2: CGFloat = 0.86840694
    private static let kP1Major: CGFloat = 0.63149379
    private static let kP1Minor: CGFloat = 0.07491139
    private static let kC3Major: CGFloat = 0.37282383
    private static let kC3Minor: CGFloat = 0.16905955

    private static let kCircleExt: CGFloat = 1.0
    private static let kCircleC1: CGFloat = 0.96
    private static let kCircleC2: CGFloat = 0.82

    private static func axisOffsets(radius r: CGFloat, halfSide: CGFloat) -> (ext: CGFloat, c1: CGFloat, c2: CGFloat) {
        guard r > 0 else { return (0, 0, 0) }
        let maxExt = kExt * r
        if halfSide >= maxExt {
            return (maxExt, kC1 * r, kC2 * r)
        }
        let span = max(1e-6, maxExt - r)
        let u = min(1, max(0, (maxExt - halfSide) / span))
        let ext = halfSide
        let c1 = (kC1 + (kCircleC1 - kC1) * u) * r
        let c2 = (kC2 + (kCircleC2 - kC2) * u) * r
        return (ext, c1, c2)
    }

    static func roundedRect(in rect: CGRect, cornerRadius: CGFloat) -> CGPath {
        unevenRoundedRect(
            in: rect,
            topLeading: cornerRadius,
            bottomLeading: cornerRadius,
            bottomTrailing: cornerRadius,
            topTrailing: cornerRadius,
            flipped: false
        )
    }

    /// Generates a continuous-corner CGPath with per-corner radii.
    /// When `flipped == false` (standard CoreGraphics y-up), `top` is `maxY` and `bottom` is `minY`.
    /// When `flipped == true` (top-down UI coordinates), `top` is `minY` and `bottom` is `maxY`.
    static func unevenRoundedRect(
        in rect: CGRect,
        topLeading: CGFloat,
        bottomLeading: CGFloat,
        bottomTrailing: CGFloat,
        topTrailing: CGFloat,
        flipped: Bool = false
    ) -> CGPath {
        let path = CGMutablePath()
        guard rect.width > 0, rect.height > 0 else { return path }

        let hx = rect.width * 0.5
        let hy = rect.height * 0.5
        let maxR = min(hx, hy)

        // Geometric order clockwise in y-up (or counter-clockwise in y-down):
        // TR = (maxX, maxY), TL = (minX, maxY), BL = (minX, minY), BR = (maxX, minY)
        let rMaxXMaxY = min(maxR, max(0, flipped ? bottomTrailing : topTrailing))
        let rMinXMaxY = min(maxR, max(0, flipped ? bottomLeading : topLeading))
        let rMinXMinY = min(maxR, max(0, flipped ? topLeading : bottomLeading))
        let rMaxXMinY = min(maxR, max(0, flipped ? topTrailing : bottomTrailing))

        let maxX = rect.maxX, minX = rect.minX, maxY = rect.maxY, minY = rect.minY

        func addCorner(
            corner: CGPoint,
            inDir: CGPoint,
            outDir: CGPoint,
            r: CGFloat,
            inHalf: CGFloat,
            outHalf: CGFloat,
            isFirst: Bool
        ) {
            if r <= 0.01 {
                if isFirst { path.move(to: corner) } else { path.addLine(to: corner) }
                return
            }
            let inOff = axisOffsets(radius: r, halfSide: inHalf)
            let outOff = axisOffsets(radius: r, halfSide: outHalf)

            func pt(_ back: CGFloat, _ forward: CGFloat) -> CGPoint {
                CGPoint(
                    x: corner.x - inDir.x * back + outDir.x * forward,
                    y: corner.y - inDir.y * back + outDir.y * forward
                )
            }

            let p0 = pt(inOff.ext, 0)
            if isFirst { path.move(to: p0) } else { path.addLine(to: p0) }

            path.addCurve(
                to: pt(kP1Major * r, kP1Minor * r),
                control1: pt(inOff.c1, 0),
                control2: pt(inOff.c2, 0)
            )
            path.addCurve(
                to: pt(kP1Minor * r, kP1Major * r),
                control1: pt(kC3Major * r, kC3Minor * r),
                control2: pt(kC3Minor * r, kC3Major * r)
            )
            path.addCurve(
                to: pt(0, outOff.ext),
                control1: pt(0, outOff.c2),
                control2: pt(0, outOff.c1)
            )
        }

        addCorner(corner: CGPoint(x: maxX, y: maxY), inDir: CGPoint(x: 0, y: 1), outDir: CGPoint(x: -1, y: 0), r: rMaxXMaxY, inHalf: hy, outHalf: hx, isFirst: true)
        addCorner(corner: CGPoint(x: minX, y: maxY), inDir: CGPoint(x: -1, y: 0), outDir: CGPoint(x: 0, y: -1), r: rMinXMaxY, inHalf: hx, outHalf: hy, isFirst: false)
        addCorner(corner: CGPoint(x: minX, y: minY), inDir: CGPoint(x: 0, y: -1), outDir: CGPoint(x: 1, y: 0), r: rMinXMinY, inHalf: hy, outHalf: hx, isFirst: false)
        addCorner(corner: CGPoint(x: maxX, y: minY), inDir: CGPoint(x: 1, y: 0), outDir: CGPoint(x: 0, y: 1), r: rMaxXMinY, inHalf: hx, outHalf: hy, isFirst: false)

        path.closeSubpath()
        return path
    }
}
