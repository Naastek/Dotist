import AppKit
import Combine
import CoreText
import CryptoKit
import DotistCore
import Foundation

/// Metadata for an optional open-source sans-serif font fetched on demand from the
/// official Google Fonts GitHub repository and verified with pinned SHA-256 digests.
struct DownloadableFontSpec: Equatable, Sendable {
    enum Group: Sendable {
        case latin
        case cjk
    }

    let id: String
    let displayName: String
    let familyName: String
    let fileName: String
    let sizeLabel: String
    let group: Group
    let relativeOFLPath: String
    let ttfSHA256: String
    let licenseSHA256: String

    private static let googleFontsCommit = "6c1dbe27dcf7d817d4b62cec033ba77fa8e2a5ec"

    var ttfURL: URL {
        URL(string: "https://raw.githubusercontent.com/google/fonts/\(Self.googleFontsCommit)/ofl/\(relativeOFLPath)")!
    }

    var licenseURL: URL {
        let folder = relativeOFLPath.split(separator: "/").first.map(String.init) ?? relativeOFLPath
        return URL(string: "https://raw.githubusercontent.com/google/fonts/\(Self.googleFontsCommit)/ofl/\(folder)/OFL.txt")!
    }
}

/// Manages optional on-demand open-source fonts stored in `<DOTIST_DATA_DIR>/Fonts/`.
/// Only `AtkinsonHyperlegibleNext.ttf` (216 KB) ships inside the app bundle; all other
/// optional fonts are downloaded only when selected by the user, verified via SHA-256,
/// and hot-registered into the running process without restarting Dotist.
@MainActor
final class FontDownloadManager: ObservableObject {
    static let shared = FontDownloadManager()

    static let catalog: [DownloadableFontSpec] = [
        // Curated Google Fonts Latin sans-serif (~220–300 KB each)
        DownloadableFontSpec(
            id: "plus-jakarta-sans",
            displayName: "Plus Jakarta Sans",
            familyName: "Plus Jakarta Sans",
            fileName: "PlusJakartaSans",
            sizeLabel: "280 KB",
            group: .latin,
            relativeOFLPath: "plusjakartasans/PlusJakartaSans%5Bwght%5D.ttf",
            ttfSHA256: "89b3fb38aa0d275d7a731d0d817a4f1622b316b4d7fbdedcf02ee9099ff68bc8",
            licenseSHA256: "995c7199cab65954f545996326755daee7b63cc6b42b06c13da1f9502ab08a99"
        ),
        DownloadableFontSpec(
            id: "figtree",
            displayName: "Figtree",
            familyName: "Figtree",
            fileName: "Figtree",
            sizeLabel: "260 KB",
            group: .latin,
            relativeOFLPath: "figtree/Figtree%5Bwght%5D.ttf",
            ttfSHA256: "26ad3db9b31ff7dde67a91ff515d022d2f495cd506590699cf264f0bfe6fb714",
            licenseSHA256: "140d37233e7f3ce7313798befa9600893bcceaf41a55fa0fa5ad52f7f657a268"
        ),
        DownloadableFontSpec(
            id: "source-sans-3",
            displayName: "Source Sans 3",
            familyName: "Source Sans 3",
            fileName: "SourceSans3",
            sizeLabel: "290 KB",
            group: .latin,
            relativeOFLPath: "sourcesans3/SourceSans3%5Bwght%5D.ttf",
            ttfSHA256: "042fe2cc0b933e328410d7acbd0aa6a1873dca5aef81875f4bc214b08825c7b9",
            licenseSHA256: ""
        ),
        DownloadableFontSpec(
            id: "public-sans",
            displayName: "Public Sans",
            familyName: "Public Sans",
            fileName: "PublicSans",
            sizeLabel: "290 KB",
            group: .latin,
            relativeOFLPath: "publicsans/PublicSans%5Bwght%5D.ttf",
            ttfSHA256: "d75a7dc1a27eb9e336d5b33f55489d2ecb5621bf694d5c43b2415bce2ca830a8",
            licenseSHA256: "157a9e77f7580246e97c769490e2e977ae94399f9d30f4556015c41fe8c28bac"
        ),
        DownloadableFontSpec(
            id: "work-sans",
            displayName: "Work Sans",
            familyName: "Work Sans",
            fileName: "WorkSans",
            sizeLabel: "300 KB",
            group: .latin,
            relativeOFLPath: "worksans/WorkSans%5Bwght%5D.ttf",
            ttfSHA256: "f50f61f2ba738e239442d40bf1069adb195c224b6a5a73a581fc2f3ed62a9f63",
            licenseSHA256: "749aca05078664ce682dce1b1b10096ac397cb088c1a6df4e1bb56f0092a9272"
        ),
        DownloadableFontSpec(
            id: "rubik",
            displayName: "Rubik",
            familyName: "Rubik",
            fileName: "Rubik",
            sizeLabel: "270 KB",
            group: .latin,
            relativeOFLPath: "rubik/Rubik%5Bwght%5D.ttf",
            ttfSHA256: "1b3a7437ba2af80e465e773ed60c5036d1ba6ace492d89046dbcf18fb31e4e88",
            licenseSHA256: "472cbe7c25441df63e9c7864b43eb3c0f4b3df950c66a76224e6cfe1eae843fb"
        ),
        DownloadableFontSpec(
            id: "quicksand",
            displayName: "Quicksand",
            familyName: "Quicksand",
            fileName: "Quicksand",
            sizeLabel: "220 KB",
            group: .latin,
            relativeOFLPath: "quicksand/Quicksand%5Bwght%5D.ttf",
            ttfSHA256: "39c9b64223561f56aaff6062a6f04063c4fc86809ad6768722c06614d977e1cc",
            licenseSHA256: "14d28541780d90f6577bb7abcc6f005bf6969614294e75c82abb8758a696ad46"
        ),
        // Curated Google Fonts CJK sans-serif (downloaded individually per script)
        DownloadableFontSpec(
            id: "noto-sans-sc",
            displayName: "Noto Sans SC",
            familyName: "Noto Sans SC",
            fileName: "NotoSansSC",
            sizeLabel: "16 MB",
            group: .cjk,
            relativeOFLPath: "notosanssc/NotoSansSC%5Bwght%5D.ttf",
            ttfSHA256: "a3041811a78c361b1de50f953c805e0244951c21c5bd412f7232ef0d899af0da",
            licenseSHA256: ""
        ),
        DownloadableFontSpec(
            id: "noto-sans-tc",
            displayName: "Noto Sans TC",
            familyName: "Noto Sans TC",
            fileName: "NotoSansTC",
            sizeLabel: "12 MB",
            group: .cjk,
            relativeOFLPath: "notosanstc/NotoSansTC%5Bwght%5D.ttf",
            ttfSHA256: "864727d210d54f2537bbe23b3a839436c3992af72de9322af5270897246bd44f",
            licenseSHA256: ""
        ),
        DownloadableFontSpec(
            id: "noto-sans-jp",
            displayName: "Noto Sans JP",
            familyName: "Noto Sans JP",
            fileName: "NotoSansJP",
            sizeLabel: "10 MB",
            group: .cjk,
            relativeOFLPath: "notosansjp/NotoSansJP%5Bwght%5D.ttf",
            ttfSHA256: "c2f3b4d463500a2ddcd3849cded1fceeb9fd6d1c32e6cbecd568453ba50fc68f",
            licenseSHA256: ""
        ),
    ]

    static let specsByID: [String: DownloadableFontSpec] = Dictionary(
        uniqueKeysWithValues: catalog.map { ($0.id, $0) }
    )

    static func spec(for id: String) -> DownloadableFontSpec? {
        specsByID[id]
    }

    typealias DataFetcher = @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> Data

    @Published private(set) var activeProgress: [String: Double] = [:]
    @Published private(set) var lastError: String?
    @Published private(set) var revision: UInt64 = 0

    let directoryOverride: URL?
    private let fetcher: DataFetcher
    private var inFlightTasks: [String: Task<Void, Error>] = [:]

    var fontsDirectory: URL {
        directoryOverride ?? TaskStore.dataDirectory.appendingPathComponent("Fonts", isDirectory: true)
    }

    init(directoryOverride: URL? = nil, fetcher: DataFetcher? = nil) {
        self.directoryOverride = directoryOverride
        self.fetcher = fetcher ?? Self.defaultFetch
    }

    func ttfURL(for spec: DownloadableFontSpec) -> URL {
        fontsDirectory.appendingPathComponent("\(spec.fileName).ttf")
    }

    func licenseFileURL(for spec: DownloadableFontSpec) -> URL {
        fontsDirectory.appendingPathComponent("\(spec.fileName)-OFL.txt")
    }

    func isDownloaded(_ id: String) -> Bool {
        guard let spec = Self.spec(for: id) else { return true }
        return FileManager.default.fileExists(atPath: ttfURL(for: spec).path)
    }

    func cachedBytes() -> Int64 {
        let dir = fontsDirectory
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for url in items where url.pathExtension == "ttf" || url.lastPathComponent.hasSuffix("-OFL.txt") {
            if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    static func formattedByteCount(_ bytes: Int64) -> String {
        if bytes >= 1_000_000 {
            return String(format: "%.1f MB", Double(bytes) / 1_000_000.0)
        }
        return String(format: "%d KB", max(1, Int((Double(bytes) / 1000.0).rounded())))
    }

    func registerCachedFonts() {
        let dir = fontsDirectory
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        for spec in Self.catalog {
            let url = dir.appendingPathComponent("\(spec.fileName).ttf")
            if FileManager.default.fileExists(atPath: url.path) {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }

    func download(_ id: String) async throws {
        guard let spec = Self.spec(for: id) else { return }
        if isDownloaded(id) {
            CTFontManagerRegisterFontsForURL(ttfURL(for: spec) as CFURL, .process, nil)
            DotistDesign.invalidateFontCaches()
            return
        }
        if let existing = inFlightTasks[id] {
            try await existing.value
            return
        }

        lastError = nil
        activeProgress[id] = 0.02

        let fetcher = self.fetcher
        let dir = self.fontsDirectory
        let targetTTF = ttfURL(for: spec)
        let targetLicense = licenseFileURL(for: spec)

        let task = Task<Void, Error> { @MainActor in
            defer {
                self.activeProgress.removeValue(forKey: id)
                self.inFlightTasks.removeValue(forKey: id)
            }
            do {
                let fontData = try await fetcher(spec.ttfURL) { fraction in
                    Task { @MainActor in
                        guard self.activeProgress[id] != nil else { return }
                        self.activeProgress[id] = min(0.96, max(0.04, fraction * 0.94))
                    }
                }
                let actualSHA = Self.sha256Hex(of: fontData)
                guard actualSHA == spec.ttfSHA256 else {
                    throw TaskStoreError("字体文件校验失败，请重试")
                }

                let licenseData = try await fetcher(spec.licenseURL) { _ in }
                if !spec.licenseSHA256.isEmpty {
                    let licenseSHA = Self.sha256Hex(of: licenseData)
                    guard licenseSHA == spec.licenseSHA256 else {
                        throw TaskStoreError("字体许可证校验失败，请重试")
                    }
                }

                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try fontData.write(to: targetTTF, options: .atomic)
                try licenseData.write(to: targetLicense, options: .atomic)

                var cfError: Unmanaged<CFError>?
                let ok = CTFontManagerRegisterFontsForURL(targetTTF as CFURL, .process, &cfError)
                if !ok {
                    // Already registered in-process is harmless if family now resolves.
                    let resolved = NSFont(name: spec.familyName, size: 13) != nil
                        || DotistDesign.familyFont(spec.familyName, size: 13, weight: .regular) != nil
                    if !resolved {
                        try? FileManager.default.removeItem(at: targetTTF)
                        throw TaskStoreError("无法加载已下载的字体")
                    }
                }
                self.activeProgress[id] = 1.0
                DotistDesign.invalidateFontCaches()
                self.revision &+= 1
            } catch {
                let msg = (error as? TaskStoreError)?.message ?? "字体下载失败，请检查网络连接"
                self.lastError = msg
                throw TaskStoreError(msg)
            }
        }

        inFlightTasks[id] = task
        try await task.value
    }

    func clearDownloadedFonts() throws {
        for (_, task) in inFlightTasks {
            task.cancel()
        }
        inFlightTasks.removeAll()
        activeProgress.removeAll()
        lastError = nil

        let dir = fontsDirectory
        if FileManager.default.fileExists(atPath: dir.path) {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for url in files where url.pathExtension == "ttf" {
                CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
            }
            try FileManager.default.removeItem(at: dir)
        }
        DotistDesign.invalidateFontCaches()
        revision &+= 1
    }

    nonisolated static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static let defaultFetch: DataFetcher = { url, onProgress in
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 120
        let delegate = ProgressSessionDelegate(onProgress: onProgress)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await delegate.fetch(url: url, in: session)
    }
}

private final class ProgressSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let onProgress: @Sendable (Double) -> Void
    private var buffer = Data()
    private var expectedLength: Int64 = -1
    private var continuation: CheckedContinuation<Data, Error>?

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func fetch(url: URL, in session: URLSession) async throws -> Data {
        var task: URLSessionDataTask?
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                lock.withLock { self.continuation = cont }
                let created = session.dataTask(with: url)
                task = created
                created.resume()
            }
        } onCancel: {
            task?.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            completionHandler(.cancel)
            finish(with: .failure(URLError(.badServerResponse)))
            return
        }
        lock.withLock {
            expectedLength = response.expectedContentLength
            if expectedLength > 0 {
                buffer.reserveCapacity(Int(min(expectedLength, 32_000_000)))
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let fraction: Double? = lock.withLock {
            buffer.append(data)
            guard expectedLength > 0 else { return nil }
            return min(1.0, Double(buffer.count) / Double(expectedLength))
        }
        if let fraction {
            onProgress(fraction)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(with: .failure(error))
        } else {
            let data = lock.withLock { buffer }
            onProgress(1.0)
            finish(with: .success(data))
        }
    }

    private func finish(with result: Result<Data, Error>) {
        let cont = lock.withLock { () -> CheckedContinuation<Data, Error>? in
            let current = continuation
            continuation = nil
            return current
        }
        cont?.resume(with: result)
    }
}
