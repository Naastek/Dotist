import Foundation
import XCTest

extension XCTestCase {
    /// Creates an isolated `UserDefaults` suite and removes both its persistent domain
    /// and any backing plist left by `cfprefsd` in `~/Library/Preferences/` on teardown.
    func makeTestDefaults(prefix: String = "case", file: StaticString = #filePath, line: UInt = #line) throws -> UserDefaults {
        let suite = "dotist-test-\(prefix)-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite), file: file, line: line)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            defaults.synchronize()
            let prefs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
            if let entries = try? FileManager.default.contentsOfDirectory(at: prefs, includingPropertiesForKeys: nil) {
                for url in entries where url.lastPathComponent == "\(suite).plist" || url.lastPathComponent.hasPrefix("\(suite).plist.") {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
        return defaults
    }
}

enum TestArtifacts {
    /// Returns a writable directory only when explicitly requested via `env` or
    /// `DOTIST_SAVE_TEST_ARTIFACTS=1` (placed under `.cache/test-artifacts/<subdir>`).
    static func optionalDirectory(env: String? = nil, subdir: String = "general") -> URL? {
        let environment = ProcessInfo.processInfo.environment
        let target: URL
        if let env, let custom = environment[env], !custom.isEmpty {
            target = URL(fileURLWithPath: custom)
        } else if environment["DOTIST_SAVE_TEST_ARTIFACTS"] == "1" {
            let repo = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            target = repo.appendingPathComponent(".cache/test-artifacts/\(subdir)")
        } else {
            return nil
        }
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }
}
