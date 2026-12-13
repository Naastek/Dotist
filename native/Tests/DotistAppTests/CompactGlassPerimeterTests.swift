import AppKit
import XCTest
@testable import DotistApp

/// These assertions concern the physical Liquid Glass perimeter rim only. They
/// cannot establish WindowServer glass appearance in an active or inactive window.
@MainActor
final class CompactGlassPerimeterTests: XCTestCase {
    func testCompactPerimeterRemainsVisibleAlongBothArcsAndStraightEdges() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for width in [CGFloat(48), 96, 144, 240, 440] {
                for scale in [CGFloat(1), 2] {
                    let size = CGSize(width: width, height: 48)
                    let form: LiquidGlassOpticsRenderer.FormKind = width <= 60 ? .bubble : .strip
                    let cgImage = try XCTUnwrap(LiquidGlassOpticsRenderer.rimImage(
                        size: size,
                        cornerRadius: 24,
                        form: form,
                        dark: scheme == .dark,
                        scale: scale
                    ))
                    let image = NSBitmapImageRep(cgImage: cgImage)
                    let path = DotistContinuousPath.roundedRect(in: CGRect(origin: .zero, size: size), cornerRadius: 24)
                    // The neighborhood includes the inward stroke and tolerates
                    // antialiasing at 1x without relying on one edge pixel.
                    for point in perimeterPoints(path) {
                        var peak: CGFloat = 0
                        let reach = Int(ceil(scale * 1.5))
                        for dy in -reach...reach {
                            for dx in -reach...reach {
                                let x = Int(point.x * scale) + dx
                                let y = Int(point.y * scale) + dy
                                guard (0..<image.pixelsWide).contains(x), (0..<image.pixelsHigh).contains(y) else { continue }
                                let pixel = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                                // Premultiplied white contribution: a black edge
                                // cannot satisfy the continuity requirement.
                                peak = max(peak, min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) * pixel.alphaComponent)
                            }
                        }
                        XCTAssertGreaterThanOrEqual(peak, 0.05,
                            "Weak perimeter at \(point), \(scheme), width \(width), scale \(scale)")
                    }
                    XCTAssertLessThan(try XCTUnwrap(image.colorAt(x: Int(width * scale / 2), y: Int(24 * scale))).alphaComponent, 0.01,
                        "A continuous rim must leave the interior clear")
                }

                // Also confirm the live PhysicalLiquidGlassRimView mounts and paints a clear-interior rim.
                let rimView = PhysicalLiquidGlassRimView(frame: NSRect(x: 0, y: 0, width: width, height: 48))
                rimView.cornerRadius = 24
                rimView.compact = true
                rimView.isDark = scheme == .dark
                rimView.transitioning = false
                rimView.updateRim()
                let rendered = try XCTUnwrap(renderAppKitView(
                    rimView,
                    size: CGSize(width: width, height: 48),
                    scale: 2,
                    appearance: scheme == .dark ? .darkAqua : .aqua
                ))
                XCTAssertLessThan(try XCTUnwrap(rendered.colorAt(x: rendered.pixelsWide / 2, y: rendered.pixelsHigh / 2)).alphaComponent, 0.01)
            }
        }
    }

    private func perimeterPoints(_ path: CGPath) -> [CGPoint] {
        var points: [CGPoint] = []
        var current = CGPoint.zero, start = CGPoint.zero
        path.applyWithBlock { element in
            let e = element.pointee
            let from = current
            switch e.type {
            case .moveToPoint:
                current = e.points[0]; start = current; points.append(current)
            case .addLineToPoint, .closeSubpath:
                let end = e.type == .closeSubpath ? start : e.points[0]
                for step in 1...32 {
                    let t = CGFloat(step) / 32
                    points.append(CGPoint(x: from.x + (end.x - from.x) * t, y: from.y + (end.y - from.y) * t))
                }
                current = end
            case .addCurveToPoint:
                let a = e.points[0], b = e.points[1], end = e.points[2]
                for step in 1...32 {
                    let t = CGFloat(step) / 32, u = 1 - t
                    points.append(CGPoint(x: u*u*u*from.x + 3*u*u*t*a.x + 3*u*t*t*b.x + t*t*t*end.x,
                        y: u*u*u*from.y + 3*u*u*t*a.y + 3*u*t*t*b.y + t*t*t*end.y))
                }
                current = end
            case .addQuadCurveToPoint:
                let a = e.points[0], end = e.points[1]
                for step in 1...32 {
                    let t = CGFloat(step) / 32, u = 1 - t
                    points.append(CGPoint(x: u*u*from.x + 2*u*t*a.x + t*t*end.x,
                        y: u*u*from.y + 2*u*t*a.y + t*t*end.y))
                }
                current = end
            @unknown default: break
            }
        }
        return points
    }
}
