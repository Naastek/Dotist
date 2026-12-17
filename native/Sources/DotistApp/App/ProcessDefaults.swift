import AppKit
import Foundation

enum DotistQAConfig {
    static let bundleIdentifier = "dev.codex.dotist-native-qa"
    static var isQAApp: Bool { Bundle.main.bundleIdentifier == bundleIdentifier }

    static func appendLogLine(_ line: String, fileName: String) {
        guard let directory = ProcessInfo.processInfo.environment["DOTIST_DATA_DIR"] else { return }
        let url = URL(fileURLWithPath: directory).appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: url.path) {
            _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }
}

// Opt-in QA diagnostics record event routing without task text or user data.
func shortcutTrace(_ message: String) {
    guard DotistQAConfig.isQAApp,
          ProcessInfo.processInfo.environment["DOTIST_SHORTCUT_TRACE"] == "1" else { return }
    let line = "\(Date().timeIntervalSince1970) \(message) active=\(NSApp.isActive) key=\(NSApp.keyWindow?.title ?? "nil") front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil")\n"
    DotistQAConfig.appendLogLine(line, fileName: "shortcut-trace.log")
}

/// Ephemeral in-memory UserDefaults used under XCTest so parallel xctest
/// worker processes never race via cfprefsd or pollute ~/Library/Preferences.
final class EphemeralTestDefaults: UserDefaults {
    private let lock = NSLock()
    private var storage: [String: Any] = [:]

    override func object(forKey defaultName: String) -> Any? {
        lock.withLock { storage[defaultName] }
    }
    override func set(_ value: Any?, forKey defaultName: String) {
        lock.lock()
        defer { lock.unlock() }
        if let value { storage[defaultName] = value } else { storage.removeValue(forKey: defaultName) }
    }
    override func removeObject(forKey defaultName: String) {
        lock.withLock { _ = storage.removeValue(forKey: defaultName) }
    }
    override func string(forKey defaultName: String) -> String? { object(forKey: defaultName) as? String }
    override func stringArray(forKey defaultName: String) -> [String]? { object(forKey: defaultName) as? [String] }
    override func array(forKey defaultName: String) -> [Any]? { object(forKey: defaultName) as? [Any] }
    override func dictionary(forKey defaultName: String) -> [String: Any]? { object(forKey: defaultName) as? [String: Any] }
    override func data(forKey defaultName: String) -> Data? { object(forKey: defaultName) as? Data }
    override func bool(forKey defaultName: String) -> Bool {
        if let b = object(forKey: defaultName) as? Bool { return b }
        if let n = object(forKey: defaultName) as? NSNumber { return n.boolValue }
        return false
    }
    override func integer(forKey defaultName: String) -> Int {
        if let i = object(forKey: defaultName) as? Int { return i }
        if let n = object(forKey: defaultName) as? NSNumber { return n.intValue }
        return 0
    }
    override func double(forKey defaultName: String) -> Double {
        if let d = object(forKey: defaultName) as? Double { return d }
        if let n = object(forKey: defaultName) as? NSNumber { return n.doubleValue }
        return 0
    }
    override func float(forKey defaultName: String) -> Float {
        if let f = object(forKey: defaultName) as? Float { return f }
        if let n = object(forKey: defaultName) as? NSNumber { return n.floatValue }
        return 0
    }
}

enum DotistProcessDefaults {
    static let standard: UserDefaults = NSClassFromString("XCTestCase") != nil
        ? EphemeralTestDefaults()
        : .standard
}
