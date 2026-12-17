import AppKit

extension NSGlassEffectView {
    /// Safely toggles macOS 27 interactive Liquid Glass without breaking macOS 26 SDK builds.
    func setDotistInteractive(_ enabled: Bool) {
        if #available(macOS 27.0, *) {
            let selector = NSSelectorFromString("setEffectIsInteractive:")
            if responds(to: selector) {
                setValue(enabled, forKey: "effectIsInteractive")
            }
        }
    }
}
