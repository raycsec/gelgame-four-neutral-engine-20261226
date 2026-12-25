import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

struct ImportProgress {
    let fraction: Double
    let message: String
}

enum ImportFailure: LocalizedError {
    case badHeader, badFile(String), repeatedPath, damaged(String), invalidRoute, noCapacity, cancelled
    var errorDescription: String? {
        switch self {
        case .badHeader: return "无法识别资源包。请选择未压缩的 .ffpack 文件。"
        case .badFile(let path): return "资源包包含无效的文件或路径（\(path)）。"
        case .repeatedPath: return "资源包存在重复文件名，已取消安装。"
        case .damaged(let path): return "文件未通过完整性校验（\(path)）。请重新传输资源包。"
        case .invalidRoute: return "资源包中的故事文件不完整。请先导入完整包，再导入更新。"
        case .noCapacity: return "设备剩余空间不足，导入时需为新文件保留足够的空间。"
        case .cancelled: return "已取消导入，原有内容保持不变。"
        }
    }
}

protocol FileDigest {
    init()
    mutating func append(_ chunk: Data)
    mutating func hexDigest() -> String
}

#if canImport(CryptoKit)
struct SecureDigest: FileDigest {
    private var state = SHA256()
    mutating func append(_ chunk: Data) { state.update(data: chunk) }
    mutating func hexDigest() -> String { state.finalize().map { String(format: "%02x", $0) }.joined() }
}
#endif

/// Per-work gain calibration. Only verified masters receive encoder-gain
/// compensation. User replacements keep the work's base gain. This cache is
/// confined to the serial audio queue and discarded on a project switch.
struct MixCalibration<Digest: FileDigest> {
    private struct Stamp: Equatable {
        let bytes: Int
        let inode: UInt64
        let modified: Date
        init?(_ url: URL) {
            guard url.isFileURL,
                  let a = try? FileManager.default.attributesOfItem(atPath:url.path),
                  let bytes = a[.size] as? NSNumber, let inode = a[.systemFileNumber] as? NSNumber,
                  let modified = a[.modificationDate] as? Date else { return nil }
            self.bytes = bytes.intValue
            self.inode = inode.uint64Value
            self.modified = modified
        }
    }
    private var cache: [URL:(Stamp,String)] = [:]
    private let profile: InitialMix?
    var master: Double { profile?.master ?? 1 }
    init(_ mix: InitialMix?) { profile = mix?.valid == true ? mix : nil }

    mutating func gain(_ url: URL, music: Bool) -> Double {
        let key = (music ? "BGM/" : "SE/") + url.lastPathComponent
        guard let profile, let item = profile.restored?[key],
              let stamp=Stamp(url), stamp.bytes == item.bytes else { return master }
        if let (prior,digest) = cache[url], prior == stamp {
            return profile.gain(for:key,verifiedDigest:digest)
        }
        do {
            let input = try FileHandle(forReadingFrom:url)
            defer { try? input.close() }
            var hash=Digest()
            var bytes=0
            while let chunk=try input.read(upToCount:256*1024), !chunk.isEmpty {
                bytes += chunk.count
                guard bytes <= item.bytes else { return master }
                hash.append(chunk)
            }
            guard bytes == item.bytes, stamp == Stamp(url) else { return master }
            let digest = hash.hexDigest()
            if cache.count >= 256 { cache.removeAll(keepingCapacity:true) }
            cache[url] = (stamp,digest)
            return profile.gain(for:key,verifiedDigest:digest)
        } catch { return master }
    }
}

/// Streaming, bounded-memory importer for FFPACK01. Only the validated directory list is committed.
/// A patch can update a single subtitle file, or add a separate language track to an existing install.
struct PackInstaller<Digest: FileDigest> {
    let paths: MediaPaths

    struct Entry: Decodable {
        let path: String
        let size: Int
        let sha256: String
    }

    struct Manifest: Decodable {
        let files: [Entry]
        let mode: String?
        let project: String?
    }

    private static func validate(_ path: String) -> Bool {
        if ["story.json", "Locales/zh.json", "Locales/ja.json"].contains(path) { return true }
        guard path.utf8.count <= 768,
              !path.contains("\\"), !path.contains(":"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.count <= 8,
              parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.count <= 220 }) else {
            return false
        }
        let ext = (path as NSString).pathExtension.lowercased()
        switch parts[0] {
        case "Art":
            return ["png", "jpg", "jpeg", "webp", "heic", "grd"].contains(ext)
        case "Movie": return MediaPaths.validFilm(path)
        case "Bonus": return MediaPaths.validBonus(path)
        case "Voice":
            return parts.count == 3 && ["ja", "zh"].contains(parts[1]) && ext == "m4a"
        case "SE", "BGM":
            return parts.count == 2 && ext == "m4a"
        default: return false
        }
    }

    private func read(_ reader: FileHandle, bytes: Int, name: String) throws -> Data {
        var buffer = Data()
        while buffer.count < bytes {
            guard let data = try reader.read(upToCount: bytes - buffer.count), !data.isEmpty else {
                throw ImportFailure.damaged(name)
            }
            buffer.append(data)
        }
        return buffer
    }

    private func unpack(_ entry: Entry, to root: URL, from input: FileHandle,
                        progress: (Int) throws -> Void) throws {
        let destination = root.appendingPathComponent(entry.path)
        try paths.files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard paths.files.createFile(atPath: destination.path, contents: nil) else {
            throw ImportFailure.badFile(entry.path)
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var digest = Digest()
        var remaining = entry.size
        while remaining > 0 {
            let part = try read(input, bytes: min(remaining, 1_048_576), name: entry.path)
            digest.append(part)
            try output.write(contentsOf: part)
            remaining -= part.count
            try progress(part.count)
        }
        guard digest.hexDigest() == entry.sha256.lowercased() else {
            throw ImportFailure.damaged(entry.path)
        }
    }

    func install(_ url: URL,
                 cancelled: () -> Bool = { false },
                 progress: (ImportProgress) -> Void = { _ in }) throws -> (MediaPaths, StoryIndex) {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let header = try read(input, bytes: 16, name: "FFPACK01")
        guard header.prefix(8) == Data("FFPACK01".utf8) else { throw ImportFailure.badHeader }
        let length = header.dropFirst(8).reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard length > 0, length <= 32 * 1024 * 1024 else { throw ImportFailure.badHeader }
        let json = try read(input, bytes: Int(length), name: "文件清单")
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: json),
              !manifest.files.isEmpty, manifest.files.count <= 120_000,
              [nil, "full", "patch"].contains(manifest.mode) else { throw ImportFailure.badHeader }

        var total = 0
        var names = Set<String>()
        var hasAssets = false
        for item in manifest.files {
            guard item.size > 0, item.size <= 512 * 1024 * 1024, Self.validate(item.path),
                  item.sha256.utf8.count == 64 else { throw ImportFailure.badFile(item.path) }
            guard names.insert(item.path.lowercased()).inserted else { throw ImportFailure.repeatedPath }
            total += item.size
            if item.path.hasPrefix("Art/") || item.path.hasPrefix("Voice/ja/") { hasAssets = true }
        }
        let full = manifest.mode == "full" || (manifest.mode == nil && names.contains("story.json") && hasAssets)
        if full && !names.contains("story.json") { throw ImportFailure.invalidRoute }
        if let project = manifest.project, !Story.validID(project) { throw ReaderError.invalidID }
        let desiredID = manifest.project ?? paths.catalog.selected
        let previous = paths.catalog.works.first { $0.id == desiredID }
        let loose = !full && previous == nil && paths.hasLooseStory
        if !full && previous == nil && !loose && !names.contains("story.json") {
            throw ImportFailure.invalidRoute
        }

        let byteCount = try paths.files.attributesOfItem(atPath: url.path)[.size] as? NSNumber
        if let byteCount, byteCount.intValue != 16 + Int(length) + total {
            throw ImportFailure.damaged("资源包长度")
        }

        try paths.files.createDirectory(at: paths.storage, withIntermediateDirectories: true)
        #if os(iOS)
        let capacity = try? paths.storage.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = capacity?.volumeAvailableCapacityForImportantUsage, free < Int64(total) + 12_000_000 {
            throw ImportFailure.noCapacity
        }
        #endif

        let id = UUID()
        var staging = paths.storage.appendingPathComponent(id.uuidString, isDirectory: true)
        var committed = false
        try paths.files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer {
            if !committed { try? paths.files.removeItem(at: staging) }
        }
        #if os(iOS)
        var metadata = URLResourceValues()
        metadata.isExcludedFromBackup = true
        try staging.setResourceValues(metadata)
        #endif
        var copied = 0
        var nextReport = 0
        for (offset, item) in manifest.files.enumerated() {
            try unpack(item, to: staging, from: input) { count in
                if cancelled() { throw ImportFailure.cancelled }
                copied += count
                if copied >= nextReport {
                    nextReport = copied + max(total / 300, 65536)
                    progress(ImportProgress(fraction: 0.95 * Double(copied) / Double(total),
                                            message: "核对文件  \(offset + 1) / \(manifest.files.count)"))
                }
            }
        }
        if (try input.read(upToCount: 1))?.isEmpty == false { throw ImportFailure.badHeader }
        progress(ImportProgress(fraction: 0.97, message: "检查章节和选择分支"))
        let prior = previous?.folders(in: paths.storage) ?? []
        let folders = [staging] + (full ? [] : prior)
        let usesFolder = !full && (previous?.usesFolder ?? loose)
        let candidate = paths.using(folders, usesFolder: usesFolder)
        let index: StoryIndex
        do {
            index = try candidate.readStory()
            _ = try ReaderCore(index: index)
        } catch MediaPaths.ContentError.missing {
            throw ImportFailure.invalidRoute
        }
        let identity = index.story.projectID
        if let specified = manifest.project, specified != identity { throw ReaderError.foreignPatch }
        if !full, let desiredID, identity != desiredID { throw ReaderError.foreignPatch }
        if cancelled() { throw ImportFailure.cancelled }
        let ids = folders.compactMap { UUID(uuidString: $0.lastPathComponent) }
        let title = index.story.title?.clean ?? identity
        let work = InstalledStory(id: identity, title: title, chapterCount: index.story.scenes.count,
                                  versions: ids, usesFolder: usesFolder)
        var catalog = paths.catalog
        let replaced = catalog.works.first { $0.id == identity }
        catalog.works.removeAll { $0.id == identity }
        catalog.works.insert(work, at: 0)
        catalog.selected = identity
        try paths.write(catalog, to: "packages")
        committed = true
        let next = paths.mounting(catalog)
        if full {
            for old in replaced?.folders(in: paths.storage) ?? [] where old.deletingLastPathComponent().standardizedFileURL.path == paths.storage.standardizedFileURL.path {
                if UUID(uuidString: old.lastPathComponent) != nil { try? paths.files.removeItem(at: old) }
            }
        }
        progress(ImportProgress(fraction: 1, message: "导入完成"))
        return (next, index)
    }
}
