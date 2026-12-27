import AppKit
import CoreGraphics
import QuartzCore

/// Continuous optical profile of the active display, distinguishing physical panel capability
/// (e.g. XDR Mini-LED wide-gamut HDR vs IPS SDR) from live EDR headroom (which shrinks dynamically
/// even on XDR displays when system brightness is raised in bright rooms).
struct DisplayOpticsProfile: Equatable {
    /// Continuous live EDR headroom in `[0, 1]` (`0` = 1.0x SDR ceiling, `1` = >=2.0x full HDR headroom).
    let headroom: CGFloat
    /// True when the display hardware supports HDR / high-contrast wide gamut (`potential > 1.05`).
    let isHDRCapable: Bool

    static let standardHDR = DisplayOpticsProfile(headroom: 1.0, isHDRCapable: true)
    static let standardSDR = DisplayOpticsProfile(headroom: 0.0, isHDRCapable: false)

    /// Quantized cache bucket (`0...4`, 0.25 steps) to keep cached rim plates memory-bounded.
    var headroomBucket: Int { Int((min(1, max(0, headroom)) * 4).rounded()) }
    /// Convenience predicate when live EDR headroom is near the SDR 1.0 ceiling.
    var isSDR: Bool { headroom < 0.15 }
}

/// Per-screen continuous HDR / SDR optics calibration so Liquid Glass maintains crystal sheen,
/// balanced brightness, and legible edges across XDR HDR, high-brightness XDR, and IPS SDR monitors.
@MainActor
enum DotistDisplayOptics {
    /// Computes the live optical profile for `window`'s current screen.
    static func profile(for window: NSWindow?) -> DisplayOpticsProfile {
        let screen = window?.screen ?? NSScreen.main
        guard let screen else { return .standardHDR }
        let edr = screen.maximumExtendedDynamicRangeColorComponentValue
        let potential = screen.maximumPotentialExtendedDynamicRangeColorComponentValue
        let headroom = min(1.0, max(0.0, (edr - 1.0) / 1.0))
        return DisplayOpticsProfile(headroom: headroom, isHDRCapable: potential > 1.05)
    }

    /// Neutral glass body tint calibrated continuously across HDR and SDR for both Light and Dark:
    /// - Light SDR: cool-silver headroom tint carves ~7–8% luminance below #FFFFFF so white crystal glints shine.
    /// - Light HDR: ultra-light cool whisper prevents large white panels from blinding at 500+ nits while staying crystalline.
    /// - Dark SDR (IPS): deep cool obsidian suppresses IPS backlight grey-wash so facet highlights pop.
    /// - Dark HDR (Mini-LED): clear (`nil`) so native Mini-LED deep contrast shines directly through glass.
    static func neutralGlassTint(isDark: Bool, profile: DisplayOpticsProfile, isSatellite: Bool = false) -> NSColor? {
        let h = min(1, max(0, profile.headroom))
        if isDark {
            guard !profile.isHDRCapable || h < 0.15 else { return nil }
            let strength: CGFloat = (1 - h) * (profile.isHDRCapable ? 0.06 : (isSatellite ? 0.18 : 0.15))
            guard strength > 0.01 else { return nil }
            return NSColor(displayP3Red: 0.065, green: 0.09, blue: 0.135, alpha: strength)
        }
        let sdrAlpha: CGFloat = isSatellite ? 0.14 : 0.11
        let hdrAlpha: CGFloat = isSatellite ? 0.025 : 0.03
        let alpha = sdrAlpha + (hdrAlpha - sdrAlpha) * h
        return NSColor(displayP3Red: 0.955, green: 0.975, blue: 1.0, alpha: alpha)
    }
}

/// Physically-derived Liquid Glass optical rim & feathered interior mask renderer.
///
/// Synthesizes core physical optics verified across open-source Liquid Glass shaders
/// (`the-best-liquid-glass`, `liquid-glass-studio`, `LiquidGlassKit`, `temoki/lq`):
/// - Continuous-curvature superellipse rounded-rect SDF (`n = 3.25` for panels, `n = 2` for circular arcs)
/// - Convex squircle bezel height profile `prof(x) = (1 - (1 - x)^4)^0.25` and outward surface normal
/// - Grazing Fresnel rim reflection (`F = F0 + (1 - F0)(1 - cosθ)^3.5`)
/// - Dual-lobe directional specular glare (top-leading key light + opposite-side internal caustic bounce)
/// - Ultra-restrained radial micro-chromatic dispersion at the high-glare lip (warm outer / cool inner)
/// - Whisper-thin contact meniscus hairline so pure-white backdrops keep crisp silhouette definition
///
/// All optical plates are cached in `NSCache` keyed by geometry/appearance so idle CPU stays at 0%.
enum LiquidGlassOpticsRenderer {
    enum FormKind: Int {
        case bubble = 0
        case strip = 1
        case expanded = 2
    }

    private static let rimCache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 64
        return c
    }()

    private static let maskCache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 48
        return c
    }()

    /// Normalize display scale to 0.25x steps in `[1, 3]` so 1x, 1.25x, 1.5x,
    /// 2x, and 3x displays render at native sharpness without integer-rounding mismatch.
    static func effectiveScale(for scale: CGFloat) -> CGFloat {
        let clamped = min(3.0, max(1.0, scale.isFinite ? scale : 1.0))
        return (clamped * 4.0).rounded() / 4.0
    }

    /// Exact signed distance field for Apple's continuous rounded rectangle (`cornerCurve = .continuous`).
    /// Returns `< 0` inside, `0` on the boundary, `> 0` outside (in points).
    /// Using the exact continuous corner curve eliminates any corner bulge
    /// or gap relative to `NSGlassEffectView` and continuous-corner layer masks.
    struct ContinuousRoundedRectSDF {
        private enum Mode {
            case box
            case capsule(r: Double)
            case continuous(straightX: Double, straightY: Double, points: [(x: Double, y: Double)])
        }

        let hx: Double
        let hy: Double
        let r: Double
        private let mode: Mode

        init(width: Double, height: Double, cornerRadius: Double) {
            let halfX = max(0.5, width * 0.5)
            let halfY = max(0.5, height * 0.5)
            let radius = min(max(0.0, cornerRadius), min(halfX, halfY))
            hx = halfX
            hy = halfY
            r = radius

            if radius <= 0.01 {
                mode = .box
            } else {
                let rect = CGRect(x: -halfX, y: -halfY, width: 2.0 * halfX, height: 2.0 * halfY)
                let cgPath = DotistContinuousPath.roundedRect(in: rect, cornerRadius: radius)
                var rawPoints: [(x: Double, y: Double)] = []
                var current = CGPoint.zero
                var subpathStart = CGPoint.zero

                func appendIfQ1(_ pt: CGPoint) {
                    let x = Double(pt.x), y = Double(pt.y)
                    if x >= -1e-4 && y >= -1e-4 {
                        rawPoints.append((max(0.0, min(halfX, x)), max(0.0, min(halfY, y))))
                    }
                }

                cgPath.applyWithBlock { elementPtr in
                    let e = elementPtr.pointee
                    switch e.type {
                    case .moveToPoint:
                        current = e.points[0]
                        subpathStart = current
                        appendIfQ1(current)
                    case .addLineToPoint:
                        let end = e.points[0]
                        appendIfQ1(end)
                        current = end
                    case .addQuadCurveToPoint:
                        let c = e.points[0], end = e.points[1]
                        let steps = 32
                        for i in 1...steps {
                            let t = CGFloat(i) / CGFloat(steps)
                            let u = 1 - t
                            let x = u * u * current.x + 2 * u * t * c.x + t * t * end.x
                            let y = u * u * current.y + 2 * u * t * c.y + t * t * end.y
                            appendIfQ1(CGPoint(x: x, y: y))
                        }
                        current = end
                    case .addCurveToPoint:
                        let c1 = e.points[0], c2 = e.points[1], end = e.points[2]
                        let steps = 32
                        for i in 1...steps {
                            let t = CGFloat(i) / CGFloat(steps)
                            let u = 1 - t
                            let u2 = u * u, t2 = t * t
                            let x = u2 * u * current.x + 3 * u2 * t * c1.x + 3 * u * t2 * c2.x + t2 * t * end.x
                            let y = u2 * u * current.y + 3 * u2 * t * c1.y + 3 * u * t2 * c2.y + t2 * t * end.y
                            appendIfQ1(CGPoint(x: x, y: y))
                        }
                        current = end
                    case .closeSubpath:
                        appendIfQ1(subpathStart)
                        current = subpathStart
                    @unknown default:
                        break
                    }
                }

                // Isolate the Q1 corner arc: starts at (straightX, halfY) and ends at (halfX, straightY).
                let eps = 1e-3
                let curved = rawPoints.filter { $0.x < halfX - eps && $0.y < halfY - eps }
                if curved.isEmpty {
                    mode = .capsule(r: radius)
                } else {
                    let topEdgeX = rawPoints.filter { $0.y >= halfY - eps && $0.x < halfX - eps }.map(\.x).max() ?? max(0.0, halfX - radius * 1.53)
                    let rightEdgeY = rawPoints.filter { $0.x >= halfX - eps && $0.y < halfY - eps }.map(\.y).max() ?? max(0.0, halfY - radius * 1.53)
                    let straightX = min(topEdgeX, curved.map(\.x).min() ?? topEdgeX)
                    let straightY = min(rightEdgeY, curved.map(\.y).min() ?? rightEdgeY)

                    var arc = [(x: straightX, y: halfY)] + curved + [(x: halfX, y: straightY)]
                    arc.sort { a, b in
                        if abs(a.x - b.x) > 1e-6 { return a.x < b.x }
                        return a.y > b.y
                    }
                    // Deduplicate points that are essentially identical.
                    var deduped: [(x: Double, y: Double)] = []
                    deduped.reserveCapacity(arc.count)
                    for pt in arc {
                        if let last = deduped.last, hypot(pt.x - last.x, pt.y - last.y) < 1e-4 {
                            continue
                        }
                        deduped.append(pt)
                    }
                    mode = .continuous(straightX: straightX, straightY: straightY, points: deduped)
                }
            }
        }

        @inline(__always)
        func analyticalStraightNormal(qx: Double, qy: Double, eps: Double) -> (nx: Double, ny: Double)? {
            let ax = abs(qx)
            let ay = abs(qy)
            switch mode {
            case .box:
                return nil
            case .capsule(let rr):
                let straightX = hx - rr
                let straightY = hy - rr
                if ax <= straightX - eps && ay > straightY {
                    return (0.0, qy < 0.0 ? -1.0 : 1.0)
                }
                if ay <= straightY - eps && ax > straightX {
                    return (qx < 0.0 ? -1.0 : 1.0, 0.0)
                }
                return nil
            case .continuous(let straightX, let straightY, _):
                if ax <= straightX - eps && ay > straightY {
                    return (0.0, qy < 0.0 ? -1.0 : 1.0)
                }
                if ay <= straightY - eps && ax > straightX {
                    return (qx < 0.0 ? -1.0 : 1.0, 0.0)
                }
                return nil
            }
        }

        @inline(__always)
        func distance(qx: Double, qy: Double) -> Double {
            let ax = abs(qx)
            let ay = abs(qy)
            switch mode {
            case .box:
                let dx = ax - hx
                let dy = ay - hy
                return hypot(max(dx, 0), max(dy, 0)) + min(max(dx, dy), 0)
            case .capsule(let rr):
                let dx = ax - hx + rr
                let dy = ay - hy + rr
                return hypot(max(dx, 0), max(dy, 0)) + min(max(dx, dy), 0) - rr
            case .continuous(let straightX, let straightY, let points):
                if ax <= straightX && ay <= straightY {
                    return max(ax - hx, ay - hy)
                }
                if ax <= straightX {
                    return ay - hy
                }
                if ay <= straightY {
                    return ax - hx
                }

                // Point is inside the Q1 corner bounding box [straightX, hx] x [straightY, hy] (or outside it).
                var minDistSq = Double.greatestFiniteMagnitude
                let count = points.count
                for i in 0..<(count - 1) {
                    let a = points[i]
                    let b = points[i + 1]
                    let vx = b.x - a.x
                    let vy = b.y - a.y
                    let wx = ax - a.x
                    let wy = ay - a.y
                    let lenSq = vx * vx + vy * vy
                    let t = lenSq > 1e-12 ? min(1.0, max(0.0, (wx * vx + wy * vy) / lenSq)) : 0.0
                    let px = a.x + t * vx
                    let py = a.y + t * vy
                    let dx = ax - px
                    let dy = ay - py
                    let dSq = dx * dx + dy * dy
                    if dSq < minDistSq { minDistSq = dSq }
                }

                let isOutside: Bool
                if ax >= hx || ay >= hy {
                    isOutside = true
                } else {
                    // Binary search monotonic x-sorted Q1 arc to find y(ax).
                    var lo = 0
                    var hi = count - 1
                    while lo + 1 < hi {
                        let mid = (lo + hi) >> 1
                        if points[mid].x <= ax { lo = mid } else { hi = mid }
                    }
                    let a = points[lo]
                    let b = points[hi]
                    let span = b.x - a.x
                    let frac = span > 1e-9 ? (ax - a.x) / span : 0.0
                    let curveY = a.y + frac * (b.y - a.y)
                    isOutside = ay > curveY
                }

                let dist = sqrt(minDistSq)
                return isOutside ? dist : -dist
            }
        }
    }

    /// Convex squircle bezel height profile `prof(x) = (1 - (1 - x)^4)^0.25`.
    @inline(__always)
    private static func convexSquircleProfile(_ x: Double) -> Double {
        let u = 1.0 - min(1.0, max(0.0, x))
        let u2 = u * u
        return pow(max(1.0 - u2 * u2, 0.0), 0.25)
    }

    @inline(__always)
    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(1.0, max(0.0, (x - edge0) / max(edge1 - edge0, 1e-6)))
        return t * t * (3.0 - 2.0 * t)
    }

    private struct OpticalParams {
        let bezelW: Double
        let glareR: Double
        let rimW: Double
        let fresnelStrength: Double
        let glareStrength: Double
        let oppositeBias: Double
        let dispersionStrength: Double
        let meniscusStrength: Double
        let rimGain: Double

        static func resolve(form: FormKind, dark: Bool, sdrBlend: Double, ipsDarkLift: Double) -> OpticalParams {
            switch form {
            case .bubble, .strip:
                // Unified width-independent compact pill optics so 44pt → 236pt has 0% border gloss jump.
                return OpticalParams(
                    bezelW: 6.8,
                    glareR: 2.9,
                    rimW: 1.30,
                    fresnelStrength: dark ? (0.24 + 0.05 * sdrBlend) * ipsDarkLift : (0.34 + 0.06 * sdrBlend),
                    glareStrength: dark ? (0.54 + 0.11 * sdrBlend) * ipsDarkLift : (0.84 + 0.14 * sdrBlend),
                    oppositeBias: dark ? 0.44 : 0.50,
                    dispersionStrength: dark ? 0.10 : 0.13,
                    meniscusStrength: dark ? 0.27 : (0.105 + 0.12 * sdrBlend),
                    rimGain: dark ? (0.56 + 0.12 * sdrBlend) * ipsDarkLift : (0.85 + 0.11 * sdrBlend)
                )
            case .expanded:
                return OpticalParams(
                    bezelW: 6.5,
                    glareR: 2.6,
                    rimW: 1.15,
                    fresnelStrength: dark ? (0.19 + 0.05 * sdrBlend) * ipsDarkLift : (0.28 + 0.06 * sdrBlend),
                    glareStrength: dark ? (0.48 + 0.11 * sdrBlend) * ipsDarkLift : (0.78 + 0.14 * sdrBlend),
                    oppositeBias: dark ? 0.40 : 0.48,
                    dispersionStrength: dark ? 0.085 : 0.115,
                    meniscusStrength: dark ? 0.10 : (0.045 + 0.125 * sdrBlend),
                    rimGain: dark ? (0.55 + 0.12 * sdrBlend) * ipsDarkLift : (0.86 + 0.10 * sdrBlend)
                )
            }
        }
    }

    /// Cached physical optical rim image (premultiplied sRGB RGBA, 0 interior alpha).
    /// Convenience overload bridging binary `sdr` callers to continuous `DisplayOpticsProfile`.
    static func rimImage(size: CGSize, cornerRadius: CGFloat, form: FormKind, dark: Bool, scale: CGFloat, sdr: Bool = false) -> CGImage? {
        rimImage(
            size: size,
            cornerRadius: cornerRadius,
            form: form,
            dark: dark,
            scale: scale,
            profile: sdr ? .standardSDR : .standardHDR
        )
    }

    /// Width of the uniform stretchable horizontal middle band in the canonical compact 9-slice pill plate (in points).
    /// 8pt provides a 2pt bilinear guard band on each side of the 4pt stretchable core when width >= H + 4pt.
    static let compactPillCenterSlicePt: CGFloat = 8.0

    /// Canonical cached 9-slice pill rim plate (`width = hPt + 8pt`, `height = hPt`) rendered with exact
    /// C1-continuous capsule SDF + analytical normal. Stretching its center slice via `CALayer.contentsCenter`
    /// keeps 0.00% border gloss drift and 0 CPU rasterizations across every width from `hPt` (44pt) to 236pt+.
    static func compactPillRimPlate(
        height: CGFloat,
        dark: Bool,
        scale: CGFloat,
        profile: DisplayOpticsProfile
    ) -> (image: CGImage, contentsCenter: CGRect)? {
        let hPt = max(1, (height * 2).rounded() / 2)
        let stretch = compactPillCenterSlicePt
        let wPt = hPt + stretch
        let capPt = hPt * 0.5
        let guardPt: CGFloat = 2.0
        let contentsCenter = CGRect(
            x: (capPt + guardPt) / wPt,
            y: 0,
            width: max(0.01, (stretch - guardPt * 2.0) / wPt),
            height: 1.0
        )

        let s = effectiveScale(for: scale)
        let hBucket = profile.headroomBucket
        let h = Double(hBucket) / 4.0
        let sdrBlend = 1.0 - h
        let key = "pill9|\(hPt)|\(dark ? 1 : 0)|\(hBucket)|\(profile.isHDRCapable ? 1 : 0)|\(s)" as NSString
        if let cached = rimCache.object(forKey: key) {
            return (cached, contentsCenter)
        }

        let pxW = max(1, Int((wPt * s).rounded()))
        let pxH = max(1, Int((hPt * s).rounded()))
        let bytesPerRow = pxW * 4
        var buffer = [UInt8](repeating: 0, count: pxH * bytesPerRow)

        let ipsDarkLift: Double = (dark && !profile.isHDRCapable) ? 1.18 : 1.0
        let params = OpticalParams.resolve(form: .bubble, dark: dark, sdrBlend: sdrBlend, ipsDarkLift: ipsDarkLift)
        let maxActiveDepth = max(params.bezelW, params.glareR * 3.2) + 1.5
        let invScale = 1.0 / Double(s)

        let hx = Double(wPt) * 0.5
        let hy = Double(hPt) * 0.5
        let r = hy
        let straightHalfX = Double(stretch) * 0.5

        let lx = -0.45
        let ly = -0.893
        let ior = 1.48
        let f0 = pow((ior - 1.0) / (ior + 1.0), 2.0)

        for py in 0..<pxH {
            let yPt = (Double(py) + 0.5) * invScale - hy
            let rowBase = py * bytesPerRow
            for px in 0..<pxW {
                let xPt = (Double(px) + 0.5) * invScale - hx
                let ax = abs(xPt)
                let ay = abs(yPt)
                let dx = max(ax - straightHalfX, 0.0)
                let d: Double
                let nx: Double
                let ny: Double
                if dx <= 0.0 {
                    // Strictly inside the straight center slice: pure vertical outward normal, 100% x-invariant.
                    d = ay - r
                    nx = 0.0
                    ny = yPt < 0.0 ? -1.0 : 1.0
                } else {
                    let radial = hypot(dx, ay)
                    d = radial - r
                    if radial > 1e-6 {
                        nx = (xPt < 0.0 ? -1.0 : 1.0) * (dx / radial)
                        ny = (yPt < 0.0 ? -1.0 : 1.0) * (ay / radial)
                    } else {
                        nx = 0.0
                        ny = -1.0
                    }
                }

                if d >= 0.0 || -d > maxActiveDepth { continue }
                let coverage = smoothstep(0.0, 0.5 * invScale, -d)
                if coverage <= 0.001 { continue }

                shadeRimPixel(
                    buffer: &buffer,
                    index: rowBase + px * 4,
                    dIn: -d,
                    nx: nx,
                    ny: ny,
                    coverage: coverage,
                    params: params,
                    dark: dark,
                    sdrBlend: sdrBlend,
                    lx: lx,
                    ly: ly,
                    f0: f0
                )
            }
        }

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(buffer) as CFData),
              let image = CGImage(
                width: pxW, height: pxH, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: bytesPerRow, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
              ) else { return nil }

        rimCache.setObject(image, forKey: key)
        return (image, contentsCenter)
    }

    @inline(__always)
    private static func shadeRimPixel(
        buffer: inout [UInt8],
        index: Int,
        dIn: Double,
        nx: Double,
        ny: Double,
        coverage: Double,
        params: OpticalParams,
        dark: Bool,
        sdrBlend: Double,
        lx: Double,
        ly: Double,
        f0: Double
    ) {
        let bezelW = params.bezelW
        let glareR = params.glareR
        let rimW = params.rimW

        let xNorm = min(1.0, dIn / bezelW)
        var nz = 1.0
        if xNorm < 0.999 {
            let xc = max(xNorm, 0.004)
            let step = 0.004
            let slope = (convexSquircleProfile(min(1.0, xc + step)) - convexSquircleProfile(max(0.0, xc - step))) / (2.0 * step) * 0.72
            nz = 1.0 / hypot(slope, 1.0)
        }

        let fresnel = (f0 + (1.0 - f0) * pow(1.0 - nz, 3.5)) * (1.0 - smoothstep(bezelW * 0.55, bezelW, dIn))

        let nl = nx * lx + ny * ly
        let primaryArc = pow(max(nl, 0.0), 2.3)
        let causticArc = params.oppositeBias * pow(max(-nl, 0.0), 2.5)
        let geoGlare = exp(-dIn / glareR)
        let glare = (primaryArc + causticArc) * geoGlare * params.glareStrength

        let rimMask = 1.0 - smoothstep(rimW * 0.25, rimW, dIn)
        let flankQuiet = 0.14 + 0.86 * pow(abs(nl), 1.85)
        let directionalWeight = nl >= 0.0 ? 1.0 : (0.55 + 0.35 * params.oppositeBias)
        let rim = rimMask * flankQuiet * directionalWeight * params.rimGain

        let specWhite = min(1.0, fresnel * params.fresnelStrength + glare * 0.58 + rim * 0.78)

        let prismZone = (primaryArc + 0.7 * causticArc) * (1.0 - smoothstep(0.0, 2.8, dIn))
        let outerBand = exp(-pow((dIn - 0.55) / 0.55, 2.0))
        let innerBand = exp(-pow((dIn - 1.55) / 0.85, 2.0))
        let warmShift = prismZone * outerBand * params.dispersionStrength
        let coolShift = prismZone * innerBand * params.dispersionStrength

        let meniscusDecay = !dark ? (0.65 + 0.25 * sdrBlend) : 0.65
        let meniscusMask = exp(-dIn / meniscusDecay) * (1.0 - smoothstep(0.8, 1.75, dIn))
        let meniscusDir = !dark
            ? ((0.65 + 0.15 * sdrBlend) + (0.35 - 0.10 * sdrBlend) * max(-nl, 0.0))
            : (0.65 + 0.35 * max(-nl, 0.0))
        let meniscusAlpha = meniscusMask * meniscusDir * params.meniscusStrength

        let lipRamp = !dark ? (1.0 - sdrBlend * (1.0 - smoothstep(0.45, 1.15, dIn))) : 1.0
        let specEffective = specWhite * lipRamp
        let outAlpha = min(1.0, (specEffective + meniscusAlpha * (1.0 - specEffective)) * coverage)
        if outAlpha <= 0.002 { return }

        let baseR = min(1.0, specEffective + warmShift * 0.95 - coolShift * 0.35)
        let baseG = min(1.0, specEffective + warmShift * 0.25 + coolShift * 0.30)
        let baseB = min(1.0, specEffective - warmShift * 0.30 + coolShift * 0.95)

        let rPremul = max(0.0, min(outAlpha, baseR * coverage))
        let gPremul = max(0.0, min(outAlpha, baseG * coverage))
        let bPremul = max(0.0, min(outAlpha, baseB * coverage))

        buffer[index]     = UInt8((rPremul * 255.0 + 0.5).rounded(.down))
        buffer[index + 1] = UInt8((gPremul * 255.0 + 0.5).rounded(.down))
        buffer[index + 2] = UInt8((bPremul * 255.0 + 0.5).rounded(.down))
        buffer[index + 3] = UInt8((outAlpha * 255.0 + 0.5).rounded(.down))
    }

    /// Cached crystal-gloss optical rim plate calibrated continuously to the display's live EDR headroom
    /// and physical HDR capability (preventing double-white blowout on XDR while preserving luminous
    /// crystal thickness and bevel glare on SDR Light & SDR IPS Dark screens).
    static func rimImage(
        size: CGSize,
        cornerRadius: CGFloat,
        form: FormKind,
        dark: Bool,
        scale: CGFloat,
        profile: DisplayOpticsProfile
    ) -> CGImage? {
        let wPt = max(1, (size.width * 2).rounded() / 2)
        let hPt = max(1, (size.height * 2).rounded() / 2)
        let rPt = max(0, (cornerRadius * 2).rounded() / 2)
        let s = effectiveScale(for: scale)
        let hBucket = profile.headroomBucket
        let h = Double(hBucket) / 4.0 // quantized continuous headroom in [0, 1]
        let sdrBlend = 1.0 - h
        let canonicalForm: FormKind = (form == .strip) ? .bubble : form
        let key = "rim|\(wPt)|\(hPt)|\(rPt)|\(canonicalForm.rawValue)|\(dark ? 1 : 0)|\(hBucket)|\(profile.isHDRCapable ? 1 : 0)|\(s)" as NSString
        if let cached = rimCache.object(forKey: key) { return cached }

        let pxW = max(1, Int((wPt * s).rounded()))
        let pxH = max(1, Int((hPt * s).rounded()))
        let bytesPerRow = pxW * 4
        var buffer = [UInt8](repeating: 0, count: pxH * bytesPerRow)

        let sdf = ContinuousRoundedRectSDF(width: Double(wPt), height: Double(hPt), cornerRadius: Double(rPt))
        let hx = sdf.hx
        let hy = sdf.hy
        let r = sdf.r

        let ipsDarkLift: Double = (dark && !profile.isHDRCapable) ? 1.18 : 1.0
        let params = OpticalParams.resolve(form: canonicalForm, dark: dark, sdrBlend: sdrBlend, ipsDarkLift: ipsDarkLift)

        let maxActiveDepth = max(params.bezelW, params.glareR * 3.2) + 1.5
        let invScale = 1.0 / Double(s)
        let eps = 0.35

        // Studio overhead-left key light in top-left-origin point space (y down):
        // steeper overhead angle (~27° left of zenith) gives bright top/bottom meniscus
        // with genuinely quiet vertical flanks, matching Apple Liquid Glass lighting.
        let lx = -0.45
        let ly = -0.893
        let ior = 1.48
        let f0 = pow((ior - 1.0) / (ior + 1.0), 2.0)

        for py in 0..<pxH {
            let yPt = (Double(py) + 0.5) * invScale - hy
            let rowBase = py * bytesPerRow
            // Fast vertical skip when strictly inside the flat interior core
            let absY = abs(yPt)
            let verticalInterior = (hy - absY) > maxActiveDepth + r * 1.6

            for px in 0..<pxW {
                let xPt = (Double(px) + 0.5) * invScale - hx
                if verticalInterior && (hx - abs(xPt)) > maxActiveDepth + r * 1.6 {
                    continue
                }
                let d = sdf.distance(qx: xPt, qy: yPt)
                // Strictly zero exterior coverage: no pixel outside the continuous
                // corner silhouette may ever be painted at any display scale.
                if d >= 0.0 || -d > maxActiveDepth { continue }

                // Half-pixel inward antialiasing preserves the outer 0..0.5pt lip peak
                // while keeping exterior pixels strictly zero across all scales.
                let coverage = smoothstep(0.0, 0.5 * invScale, -d)
                if coverage <= 0.001 { continue }

                // Analytical normal on straight segments, central-difference SDF gradient only in corner arcs.
                let nx: Double
                let ny: Double
                if let straight = sdf.analyticalStraightNormal(qx: xPt, qy: yPt, eps: eps) {
                    nx = straight.nx
                    ny = straight.ny
                } else {
                    let gx = sdf.distance(qx: xPt + eps, qy: yPt) - sdf.distance(qx: xPt - eps, qy: yPt)
                    let gy = sdf.distance(qx: xPt, qy: yPt + eps) - sdf.distance(qx: xPt, qy: yPt - eps)
                    let gl = hypot(gx, gy)
                    nx = gl > 1e-6 ? gx / gl : 0.0
                    ny = gl > 1e-6 ? gy / gl : -1.0
                }

                shadeRimPixel(
                    buffer: &buffer,
                    index: rowBase + px * 4,
                    dIn: -d,
                    nx: nx,
                    ny: ny,
                    coverage: coverage,
                    params: params,
                    dark: dark,
                    sdrBlend: sdrBlend,
                    lx: lx,
                    ly: ly,
                    f0: f0
                )
            }
        }

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(buffer) as CFData),
              let image = CGImage(
                width: pxW, height: pxH, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: bytesPerRow, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
              ) else { return nil }

        rimCache.setObject(image, forKey: key)
        return image
    }

    /// Cached smoothly feathered interior alpha mask (`0` in the outer `insetPt` refractive rim,
    /// smoothly ramping to `1` over `featherPt` inward) matching Apple's `.continuous` curve
    /// at the active display scale to eliminate corner bleed and 1x/Retina seams.
    static func featheredInteriorMask(size: CGSize, cornerRadius: CGFloat, insetPt: CGFloat, featherPt: CGFloat, scale: CGFloat) -> CGImage? {
        let wPt = max(1, (size.width * 2).rounded() / 2)
        let hPt = max(1, (size.height * 2).rounded() / 2)
        let rPt = max(0, (cornerRadius * 2).rounded() / 2)
        let s = effectiveScale(for: scale)
        let key = "mask|\(wPt)|\(hPt)|\(rPt)|\(insetPt)|\(featherPt)|\(s)" as NSString
        if let cached = maskCache.object(forKey: key) { return cached }

        let pxW = max(1, Int((wPt * s).rounded()))
        let pxH = max(1, Int((hPt * s).rounded()))
        // 16-bit premultiplied Gray+Alpha (2 bytes/px, half the memory of RGBA) supported natively by CALayer.mask.
        let bytesPerRow = pxW * 2
        var buffer = [UInt8](repeating: 0, count: pxH * bytesPerRow)

        let sdf = ContinuousRoundedRectSDF(width: Double(wPt), height: Double(hPt), cornerRadius: Double(rPt))
        let hx = sdf.hx
        let hy = sdf.hy
        let r = sdf.r
        let innerStart = Double(insetPt)
        let innerEnd = Double(insetPt + featherPt)
        let invScale = 1.0 / Double(s)

        for py in 0..<pxH {
            let yPt = (Double(py) + 0.5) * invScale - hy
            let rowBase = py * bytesPerRow
            let yInterior = (hy - abs(yPt)) > innerEnd + r * 1.6
            for px in 0..<pxW {
                let xPt = (Double(px) + 0.5) * invScale - hx
                let alpha: UInt8
                if yInterior && (hx - abs(xPt)) > innerEnd + r * 1.6 {
                    alpha = 255
                } else {
                    let d = sdf.distance(qx: xPt, qy: yPt)
                    let dIn = -d
                    if dIn <= innerStart {
                        alpha = 0
                    } else if dIn >= innerEnd {
                        alpha = 255
                    } else {
                        let a = smoothstep(innerStart, innerEnd, dIn)
                        alpha = UInt8((a * 255.0 + 0.5).rounded(.down))
                    }
                }
                let idx = rowBase + px * 2
                buffer[idx] = alpha
                buffer[idx + 1] = alpha
            }
        }

        guard let provider = CGDataProvider(data: Data(buffer) as CFData),
              let image = CGImage(
                width: pxW, height: pxH, bitsPerComponent: 8, bitsPerPixel: 16,
                bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
              ) else { return nil }

        maskCache.setObject(image, forKey: key)
        return image
    }

    /// Canonical 2D 9-slice optical rim plate for expanded continuous-corner panels (`R = 12..24pt`).
    /// Renders one compact square plate (`2 * shoulder + 8pt`, e.g. `66×66pt` for `R = 18pt`) and stretches
    /// its uniform straight-edge middle bands via `CALayer.contentsCenter`, reducing live window resize
    /// CPU rasterization to strictly 0 across all window dimensions `>= minSize`.
    static func expandedNineSliceRimPlate(
        cornerRadius: CGFloat,
        dark: Bool,
        scale: CGFloat,
        profile: DisplayOpticsProfile
    ) -> (image: CGImage, contentsCenter: CGRect, minSize: CGSize)? {
        let rPt = max(0, (cornerRadius * 2).rounded() / 2)
        guard rPt >= 1.0 else { return nil }
        let shoulderPt = ceil(max(rPt * 1.6, 12.0))
        let stretchPt = compactPillCenterSlicePt // 8.0pt (2pt guard band + 4pt stretchable core + 2pt guard band)
        let guardPt: CGFloat = 2.0
        let sidePt = shoulderPt * 2.0 + stretchPt
        let plateSize = CGSize(width: sidePt, height: sidePt)
        guard let image = rimImage(
            size: plateSize,
            cornerRadius: rPt,
            form: .expanded,
            dark: dark,
            scale: scale,
            profile: profile
        ) else { return nil }
        let insetNorm = (shoulderPt + guardPt) / sidePt
        let spanNorm = max(0.01, (stretchPt - guardPt * 2.0) / sidePt)
        let center = CGRect(x: insetNorm, y: insetNorm, width: spanNorm, height: spanNorm)
        return (image, center, plateSize)
    }

    /// Canonical 2D 9-slice feathered interior mask plate for expanded continuous-corner panels.
    /// Stretches on GPU via `CALayer.contentsCenter` with 0 CPU mask regeneration during live window resize.
    static func nineSliceFeatheredInteriorMask(
        cornerRadius: CGFloat,
        insetPt: CGFloat,
        featherPt: CGFloat,
        scale: CGFloat
    ) -> (image: CGImage, contentsCenter: CGRect, minSize: CGSize)? {
        let rPt = max(0, (cornerRadius * 2).rounded() / 2)
        guard rPt >= 1.0 else { return nil }
        let shoulderPt = ceil(max(rPt * 1.6, insetPt + featherPt + 2.0))
        let stretchPt = compactPillCenterSlicePt
        let guardPt: CGFloat = 2.0
        let sidePt = shoulderPt * 2.0 + stretchPt
        let plateSize = CGSize(width: sidePt, height: sidePt)
        guard let image = featheredInteriorMask(
            size: plateSize,
            cornerRadius: rPt,
            insetPt: insetPt,
            featherPt: featherPt,
            scale: scale
        ) else { return nil }
        let insetNorm = (shoulderPt + guardPt) / sidePt
        let spanNorm = max(0.01, (stretchPt - guardPt * 2.0) / sidePt)
        let center = CGRect(x: insetNorm, y: insetNorm, width: spanNorm, height: spanNorm)
        return (image, center, plateSize)
    }
}

/// Pure AppKit/Core Animation view presenting the cached physical continuous-corner Liquid Glass optical rim.
final class PhysicalLiquidGlassRimView: NSView {
    var cornerRadius: CGFloat = 20 { didSet { if cornerRadius != oldValue { updateRim() } } }
    var compact: Bool = false { didSet { if compact != oldValue { updateRim() } } }
    var isDark: Bool = false { didSet { if isDark != oldValue { updateRim() } } }
    var transitioning: Bool = false { didSet { if transitioning != oldValue { updateRim() } } }

    private let imageLayer = CALayer()
    private let transitionBorderLayer = CAShapeLayer()
    private let transitionGradientLayer = CAGradientLayer()
    private(set) var usesCompactNineSlice = false
    private(set) var usesExpandedNineSlice = false

    #if DEBUG
    var debugRimImageLayer: CALayer { imageLayer }
    #endif

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        imageLayer.contentsGravity = .resize
        imageLayer.magnificationFilter = .trilinear
        imageLayer.minificationFilter = .trilinear
        layer?.addSublayer(imageLayer)

        transitionBorderLayer.fillColor = NSColor.clear.cgColor
        transitionBorderLayer.strokeColor = NSColor.white.cgColor
        transitionBorderLayer.lineWidth = 0.85
        transitionGradientLayer.startPoint = CGPoint(x: 0, y: 1)
        transitionGradientLayer.endPoint = CGPoint(x: 1, y: 0)
        transitionGradientLayer.mask = transitionBorderLayer
        transitionGradientLayer.isHidden = true
        layer?.addSublayer(transitionGradientLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateRim()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateRim()
    }

    override func layout() {
        super.layout()
        updateRim()
    }

    private var isBatchUpdating = false
    var opticsProfile: DisplayOpticsProfile = .standardHDR {
        didSet { if !isBatchUpdating && opticsProfile != oldValue { updateRim() } }
    }

    func configure(cornerRadius: CGFloat, compact: Bool, isDark: Bool, transitioning: Bool, profile: DisplayOpticsProfile) {
        let changed = self.cornerRadius != cornerRadius
            || self.compact != compact
            || self.isDark != isDark
            || self.transitioning != transitioning
            || self.opticsProfile.headroomBucket != profile.headroomBucket
            || self.opticsProfile.isHDRCapable != profile.isHDRCapable
        isBatchUpdating = true
        self.cornerRadius = cornerRadius
        self.compact = compact
        self.isDark = isDark
        self.transitioning = transitioning
        self.opticsProfile = profile
        isBatchUpdating = false
        if changed || imageLayer.contents == nil || imageLayer.frame != bounds {
            updateRim()
        }
    }

    func updateRim() {
        guard !isBatchUpdating, !isHidden else { return }
        let size = bounds.size
        guard size.width > 1, size.height > 1 else {
            DotistMotion.disableActions {
                imageLayer.contents = nil
                transitionGradientLayer.isHidden = true
            }
            return
        }
        let clampedRadius = min(max(0, cornerRadius), min(size.width, size.height) * 0.5)
        let scale = LiquidGlassOpticsRenderer.effectiveScale(
            for: window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        )
        DotistMotion.disableActions {
            imageLayer.frame = bounds
            imageLayer.contentsScale = scale
            transitionGradientLayer.frame = bounds
            transitionBorderLayer.frame = bounds

            if transitioning {
                usesCompactNineSlice = false
                usesExpandedNineSlice = false
                imageLayer.isHidden = true
                transitionGradientLayer.isHidden = false
                let insetRect = bounds.insetBy(dx: 0.425, dy: 0.425)
                let insetRadius = max(0, clampedRadius - 0.425)
                transitionBorderLayer.path = DotistContinuousPath.roundedRect(in: insetRect, cornerRadius: insetRadius)
                transitionGradientLayer.colors = [
                    NSColor.white.withAlphaComponent(isDark ? 0.36 : 0.64).cgColor,
                    NSColor.white.withAlphaComponent(0.08).cgColor,
                    NSColor.white.withAlphaComponent(isDark ? 0.22 : 0.38).cgColor
                ]
            } else {
                transitionGradientLayer.isHidden = true
                imageLayer.isHidden = false
                let isCompactPill = compact
                    && size.width >= size.height - 0.5
                    && clampedRadius >= size.height * 0.5 - 0.5
                if isCompactPill,
                   let plate = LiquidGlassOpticsRenderer.compactPillRimPlate(
                        height: size.height,
                        dark: isDark,
                        scale: scale,
                        profile: opticsProfile
                   ) {
                    usesCompactNineSlice = true
                    usesExpandedNineSlice = false
                    let hPt = max(1, (size.height * 2).rounded() / 2)
                    let stretch = LiquidGlassOpticsRenderer.compactPillCenterSlicePt
                    let wPt = hPt + stretch
                    let targetCenter: CGRect
                    if size.width >= hPt + 4.0 {
                        targetCenter = plate.contentsCenter
                    } else {
                        targetCenter = CGRect(
                            x: (hPt * 0.5) / wPt,
                            y: 0,
                            width: stretch / wPt,
                            height: 1.0
                        )
                    }
                    if imageLayer.contentsCenter != targetCenter {
                        imageLayer.contentsCenter = targetCenter
                    }
                    if (imageLayer.contents as AnyObject?) !== plate.image {
                        imageLayer.contents = plate.image
                    }
                } else if !compact,
                          let plate = LiquidGlassOpticsRenderer.expandedNineSliceRimPlate(
                            cornerRadius: clampedRadius,
                            dark: isDark,
                            scale: scale,
                            profile: opticsProfile
                          ),
                          size.width >= plate.minSize.width,
                          size.height >= plate.minSize.height {
                    usesCompactNineSlice = false
                    usesExpandedNineSlice = true
                    if imageLayer.contentsCenter != plate.contentsCenter {
                        imageLayer.contentsCenter = plate.contentsCenter
                    }
                    if (imageLayer.contents as AnyObject?) !== plate.image {
                        imageLayer.contents = plate.image
                    }
                } else {
                    usesCompactNineSlice = false
                    usesExpandedNineSlice = false
                    let fullCenter = CGRect(x: 0, y: 0, width: 1, height: 1)
                    if imageLayer.contentsCenter != fullCenter {
                        imageLayer.contentsCenter = fullCenter
                    }
                    let form: LiquidGlassOpticsRenderer.FormKind = compact ? .bubble : .expanded
                    imageLayer.contents = LiquidGlassOpticsRenderer.rimImage(
                        size: size,
                        cornerRadius: clampedRadius,
                        form: form,
                        dark: isDark,
                        scale: scale,
                        profile: opticsProfile
                    )
                }
            }
        }
    }
}
