import AppKit
import CoreGraphics

/// Pure AppKit/CoreGraphics edge insets.
struct DotistEdgeInsets: Equatable, Hashable, Sendable {
    var top: CGFloat
    var leading: CGFloat
    var bottom: CGFloat
    var trailing: CGFloat

    init(top: CGFloat = 0, leading: CGFloat = 0, bottom: CGFloat = 0, trailing: CGFloat = 0) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    static let zero = DotistEdgeInsets()
}

enum DotistColorScheme: Equatable, Hashable, Sendable {
    case light
    case dark

    static func from(_ appearance: NSAppearance?) -> DotistColorScheme {
        guard let appearance else {
            return NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        }
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    var nsAppearance: NSAppearance? {
        NSAppearance(named: self == .dark ? .darkAqua : .aqua)
    }
}

enum DotistColorContrast: Equatable, Hashable, Sendable {
    case standard
    case increased

    static func from(_ appearance: NSAppearance?) -> DotistColorContrast {
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast { return .increased }
        guard let appearance else { return .standard }
        let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
        return (match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua) ? .increased : .standard
    }
}
