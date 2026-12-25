import Foundation

struct InstalledStory: Codable, Identifiable, Sendable {
    let id: String
    let title: String
    let chapterCount: Int
    let versions: [UUID]
    let usesFolder: Bool

    func folders(in storage: URL) -> [URL] {
        versions.map { storage.appendingPathComponent($0.uuidString, isDirectory: true) }
    }
}

struct StoryCatalog: Codable, Sendable {
    var selected: String?
    var works: [InstalledStory] = []
    var current: InstalledStory? { works.first { $0.id == selected } }
}

/// The app reads data only. Filenames in an imported script are never commands or URLs.
struct MediaPaths: Sendable {
    var files: FileManager { .default }
    let documents: URL
    let packaged: URL
    let storage: URL
    let installed: [URL]
    let catalog: StoryCatalog
    let usesFolder: Bool

    init(documents: URL, packaged: URL, storage: URL,
         catalog: StoryCatalog? = nil, folders: [URL]? = nil, usesFolder: Bool? = nil) {
        self.documents = documents
        self.packaged = packaged
        self.storage = storage
        let current = catalog ?? Self.catalog(in: storage)
        self.catalog = current
        self.installed = folders ?? current.current?.folders(in: storage) ?? []
        self.usesFolder = usesFolder ?? current.current?.usesFolder ?? true
    }

    static func application() throws -> MediaPaths {
        let files = FileManager.default
        let docs = try files.url(for: .documentDirectory, in: .userDomainMask,
                                 appropriateFor: nil, create: true)
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
        let bundle = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        return MediaPaths(documents: docs, packaged: bundle.appendingPathComponent("Content"),
                          storage: support.appendingPathComponent("Reader", isDirectory: true))
    }

    var contentRoots: [URL] {
        if usesFolder {
            return installed + [documents.appendingPathComponent("Content"), documents, packaged]
        }
        return installed
    }

    func using(_ folders: [URL], usesFolder: Bool) -> MediaPaths {
        MediaPaths(documents: documents, packaged: packaged, storage: storage,
                   catalog: catalog, folders: folders, usesFolder: usesFolder)
    }

    func mounting(_ catalog: StoryCatalog) -> MediaPaths {
        MediaPaths(documents: documents, packaged: packaged, storage: storage, catalog: catalog)
    }

    static func catalog(in storage: URL) -> StoryCatalog {
        guard let data = try? Data(contentsOf: storage.appendingPathComponent("packages.json")),
              let catalog = try? JSONDecoder().decode(StoryCatalog.self, from: data) else { return StoryCatalog() }
        return catalog
    }

    func activate(_ id: String?) throws -> (MediaPaths, StoryIndex) {
        var changed = catalog
        changed.selected = id
        if id != nil && changed.current == nil { throw ReaderError.foreignPatch }
        let next = mounting(changed)
        let index = try next.readStory()
        if let id, id != index.story.projectID { throw ReaderError.foreignPatch }
        _ = try ReaderCore(index: index)
        try write(changed, to: "packages")
        return (next, index)
    }

    var hasLooseStory: Bool {
        using([], usesFolder: true).asset("story.json") != nil
    }

    func saveArea(for project: String) -> MediaPaths {
        let folder = storage.appendingPathComponent("Saves", isDirectory: true)
        let safeID = Story.validID(project) ? project : "legacy"
        return MediaPaths(documents: documents, packaged: packaged,
                          storage: folder.appendingPathComponent(safeID, isDirectory: true),
                          catalog: StoryCatalog())
    }

    // Accept only local, relative media paths. Do not follow symlinks outside a content root.
    func asset(_ relative: String, roots: [URL]? = nil) -> URL? {
        guard !relative.isEmpty, relative.utf8.count < 1024,
              relative.rangeOfCharacter(from: .controlCharacters) == nil,
              !relative.contains("\\"), !relative.contains(":"),
              relative.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }) else { return nil }
        for root in roots ?? contentRoots {
            let file = root.appendingPathComponent(relative)
            var isDirectory: ObjCBool = false
            guard files.fileExists(atPath: file.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { continue }
            let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
            let resolvedFile = file.resolvingSymlinksInPath().standardizedFileURL
            guard resolvedFile.path.hasPrefix(resolvedRoot.path + "/") else { continue }
            return resolvedFile
        }
        return nil
    }

    static func validGraphic(_ path: String) -> Bool {
        let parts = path.split(separator:"/", omittingEmptySubsequences:false)
        return parts.first == "Art" && parts.count >= 2 && parts.count <= 8
            && !path.contains("\\") && !path.contains(":") && path.utf8.count <= 768
            && path.rangeOfCharacter(from:.controlCharacters) == nil
            && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
            && ["png","jpg","jpeg","webp","heic","grd"].contains((path as NSString).pathExtension.lowercased())
    }

    func graphic(_ path: String?) -> URL? {
        guard let path, Self.validGraphic(path) else { return nil }
        return asset(path)
    }

    static func validFilm(_ path: String) -> Bool {
        path.range(of: #"^Movie/[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}\.mp4$"#, options:.regularExpression) != nil
            && path.rangeOfCharacter(from:.controlCharacters) == nil
    }
    func film(_ path: String) -> URL? {
        guard Self.validFilm(path) else { return nil }
        return asset(path)
    }

    static func validBonus(_ path: String) -> Bool {
        path.range(of:#"^Bonus/[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}\.wav\z"#, options:.regularExpression) != nil
    }

    func bonus(_ key: String) -> URL? {
        let path = "Bonus/\(key).wav"
        guard Self.validBonus(path) else { return nil }
        return asset(path)
    }

    func effect(_ key: String?) -> URL? {
        guard let key = key?.clean, !key.contains("/") else { return nil }
        return asset("SE/\(key).m4a")
    }

    func backgroundTrack(_ key: String?) -> URL? {
        guard let key = key?.clean, !key.contains("/") else { return nil }
        return asset("BGM/\(key).m4a")
    }

    struct VoiceClip: Equatable {
        let url: URL
        let language: VoiceLanguage
    }

    func clips(_ key: String?, preferred: VoiceLanguage) -> [VoiceClip] {
        guard let key, key.range(of: #"^[a-zA-Z0-9_.-]{1,160}$"#, options: .regularExpression) != nil
        else { return [] }
        let order: [VoiceLanguage] = preferred == .zh ? [.zh, .ja] : [.ja]
        return order.compactMap { language in
            guard let url = asset("Voice/\(language.rawValue)/\(key).m4a") else { return nil }
            return VoiceClip(url: url, language: language)
        }
    }

    enum ContentError: LocalizedError {
        case missing, invalid, tooLarge
        var errorDescription: String? {
            switch self {
            case .missing:
                return "找不到 story.json。请把配套的 Content 文件夹放到此应用的“文件”目录中。"
            case .invalid:
                return "无法解析 story.json。请检查文件是否完整，或移走刚导入的版本后重试。"
            case .tooLarge:
                return "故事文件过大，请检查导入的 story.json。"
            }
        }
    }

    func readStory() throws -> StoryIndex {
        guard let file = asset("story.json") else { throw ContentError.missing }
        let size = try files.attributesOfItem(atPath: file.path)[.size] as? NSNumber
        guard (size?.intValue ?? 0) <= 192 * 1024 * 1024 else { throw ContentError.tooLarge }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        var decoded: Story
        do {
            decoded = try StoryDecoder.decode(data)
        } catch {
            throw ContentError.invalid
        }
        try applyTranslations(to: &decoded)
        return try StoryIndex(story: decoded, chineseClips: chineseVoiceKeys())
    }

    private func chineseVoiceKeys() -> Set<String> {
        var keys = Set<String>()
        for root in contentRoots {
            let folder = root.appendingPathComponent("Voice/zh", isDirectory: true)
            let parent = root.resolvingSymlinksInPath().standardizedFileURL
            let resolved = folder.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(parent.path + "/"),
                  let names = try? files.contentsOfDirectory(atPath: resolved.path) else { continue }
            for name in names where name.hasSuffix(".m4a") {
                keys.insert(String(name.dropLast(4)))
            }
        }
        return keys
    }

    private struct Translation: Decodable {
        struct Edit: Decodable { let text: String?; let name: String? }
        let lines: [String: Edit]?
        let titles: [String: String]?
    }

    /// Merge patches per field, oldest first. A newer name edit does not discard an older text edit.
    private func applyTranslations(to story: inout Story) throws {
        var edits: [(URL, Bool)] = []
        for root in contentRoots.reversed() {
            for language in ["zh", "ja"] {
                if let url = asset("Locales/\(language).json", roots: [root]) {
                    edits.append((url, language == "ja"))
                }
            }
        }
        guard !edits.isEmpty else { return }
        var rows: [String: Address] = [:]
        var chapters: [String: Int] = [:]
        for (si, scene) in story.scenes.enumerated() where scene.included {
            chapters[scene.id] = si
            for (row, line) in scene.lines.enumerated() {
                rows[line.id] = Address(scene: si, row: row)
            }
        }
        for (url, japanese) in edits {
            let attrs = try files.attributesOfItem(atPath: url.path)
            guard let bytes = attrs[.size] as? NSNumber, bytes.intValue < 64 * 1024 * 1024 else {
                throw ContentError.tooLarge
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let changes = try JSONDecoder().decode(Translation.self, from: data)
            guard !(changes.titles ?? [:]).isEmpty || !(changes.lines ?? [:]).isEmpty else {
                throw ReaderError.invalidLocale(url.lastPathComponent)
            }
            for (key, title) in changes.titles ?? [:] {
                guard let si = chapters[key], title.clean != nil else { throw ReaderError.invalidLocale(key) }
                if japanese { story.scenes[si].titleJa = title }
                else { story.scenes[si].title = title }
            }
            for (key, change) in changes.lines ?? [:] {
                guard let address = rows[key], change.text != nil || change.name != nil else {
                    throw ReaderError.invalidLocale(key)
                }
                let si = address.scene
                let ri = address.row
                if let text = change.text {
                    guard text.clean != nil else { throw ReaderError.invalidLocale(key) }
                    if japanese { story.scenes[si].lines[ri].replaceJapanese(text) }
                    else { story.scenes[si].lines[ri].zh = text }
                }
                if let name = change.name {
                    guard name.clean != nil else { throw ReaderError.invalidLocale(key) }
                    if japanese { story.scenes[si].lines[ri].nameJa = name }
                    else { story.scenes[si].lines[ri].name = name }
                }
            }
        }
    }

    /// Small, independent, atomically replaced save files. One damaged slot never wipes the others.
    func read<T: Decodable>(_ type: T.Type, from key: String) -> T? {
        let path = storage.appendingPathComponent(key + ".json")
        guard let data = try? Data(contentsOf: path) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func write<T: Encodable>(_ value: T, to key: String) throws {
        let data = try JSONEncoder().encode(value)
        try files.createDirectory(at: storage, withIntermediateDirectories: true)
        try data.write(to: storage.appendingPathComponent(key + ".json"), options: .atomic)
    }
}


/// Use independent Foundation decoders only for the compact UTF-8 layout
/// emitted by the compiler. Other documents take the original path unchanged.
private enum StoryDecoder {
    static func decode(_ data: Data) throws -> Story {
        let device = ProcessInfo.processInfo
        #if os(iOS)
        if device.isLowPowerModeEnabled || device.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
            return try JSONDecoder().decode(Story.self, from: data)
        }
        #endif
        let workers = device.activeProcessorCount >= 6 && device.physicalMemory >= 5 << 30 ? 3 : 2
        guard data.count >= 2 << 20, data.count <= 32 << 20, device.activeProcessorCount >= 4,
              device.physicalMemory >= 3 << 30, data.startIndex == 0, let plan = Plan(data) else {
            return try JSONDecoder().decode(Story.self, from: data)
        }
        return try plan.decode(data, workers: workers)
    }

    private enum Section { case scenes, code }
    private struct Chunk {
        let section: Section
        let bounds: Range<Int>
    }

    /// Find object boundaries, not values. No nested value ever bypasses
    /// JSONDecoder. A key we cannot identify unambiguously cancels splitting.
    private struct Plan {
        var chunks: [Chunk] = []
        var omitted: [Range<Int>] = []

        init?(_ data: Data) {
            guard data.withUnsafeBytes({ bytes in
                var cursor = 0
                return object(bytes, &cursor, root: true) && cursor == bytes.count && omitted.count == 2
            }) else { return nil }
            // Rebuilding a metadata-heavy header costs another large Data.
            // Keep the original decoder if the two arrays cover less than half.
            let bodyBytes = omitted[0].count + omitted[1].count
            guard bodyBytes >= data.count - bodyBytes else { return nil }
        }

        private mutating func object(_ b: UnsafeRawBufferPointer, _ i: inout Int, root: Bool) -> Bool {
            guard i < b.count, b[i] == 123 else { return false } // {
            i += 1
            var keys = Set<String>()
            while i < b.count, b[i] == 34 {
                i += 1
                let start = i
                while i < b.count, (65...90).contains(b[i]) || (97...122).contains(b[i]) { i += 1 }
                guard i > start, i - start <= 32, keys.count < 32, i + 1 < b.count,
                      b[i] == 34, b[i + 1] == 58 else { return false } // ":
                let key = String(decoding: b[start..<i], as: UTF8.self)
                guard keys.insert(key).inserted else { return false }
                i += 2
                if root && key == "flow" {
                    guard object(b, &i, root: false) else { return false }
                } else if key == (root ? "scenes" : "code") {
                    guard array(b, &i, root ? .scenes : .code) else { return false }
                } else if !value(b, &i) { return false }
                guard i < b.count else { return false }
                let delimiter = b[i]
                i += 1
                if delimiter == 125 { return true } // }
                if delimiter != 44 { return false } // ,
            }
            return false
        }

        private mutating func array(_ b: UnsafeRawBufferPointer, _ i: inout Int, _ section: Section) -> Bool {
            guard i < b.count, b[i] == 91 else { return false } // [
            i += 1
            let first = i
            var begin = i
            while i < b.count, b[i] == 123 {
                let start = i
                guard value(b, &i), i < b.count, b[i - 1] == 125,
                      i - start <= 1 << 20, b[i] == 44 || b[i] == 93 else { return false }
                if i - begin >= 512 << 10 || b[i] == 93 {
                    chunks.append(Chunk(section: section, bounds: begin..<i))
                    begin = i + 1
                }
                if b[i] == 93 { // ]
                    omitted.append(first..<i)
                    i += 1
                    return true
                }
                i += 1
            }
            return false
        }

        private func value(_ b: UnsafeRawBufferPointer, _ i: inout Int) -> Bool {
            let first = i
            var depth = 0
            var quoted = false
            while i < b.count {
                let byte = b[i]
                if quoted {
                    if byte == 92 { i += 1 } // escaped byte
                    else if byte == 34 { quoted = false }
                } else {
                    switch byte {
                    case 34: quoted = true
                    case 91, 123:
                        depth += 1
                        if depth > 64 { return false }
                    case 93, 125:
                        if depth == 0 { return i > first }
                        depth -= 1
                    case 44 where depth == 0: return i > first
                    default: break
                    }
                }
                i += 1
            }
            return false
        }

        func decode(_ data: Data, workers: Int) throws -> Story {
            let results = Results(count: chunks.count)
            DispatchQueue.concurrentPerform(iterations: workers) { _ in
                while let index = results.takeJob() {
                    do {
                        let decoder = JSONDecoder()
                        if index == chunks.count {
                            var header = Data(capacity: data.count - omitted[0].count - omitted[1].count)
                            var start = 0
                            for span in omitted {
                                header.append(data[start..<span.lowerBound])
                                start = span.upperBound
                            }
                            header.append(data[start...])
                            results.store(.header(try decoder.decode(Story.self, from: header)), at: index)
                        } else {
                            let chunk = chunks[index]
                            var part = Data(capacity: chunk.bounds.count + 2)
                            part.append(91) // [
                            part.append(data[chunk.bounds])
                            part.append(93) // ]
                            switch chunk.section {
                            case .scenes:
                                results.store(.scenes(try decoder.decode([SceneBook].self, from: part)), at: index)
                            case .code:
                                results.store(.code(try decoder.decode([Instruction].self, from: part)), at: index)
                            }
                        }
                    } catch {
                        results.fail(error)
                        return
                    }
                }
            }
            return try results.assemble()
        }
    }

    /// Each worker has its own decoder. Writes are locked and the caller
    /// drains the results in source order only after concurrentPerform joins.
    private final class Results: @unchecked Sendable {
        enum Piece {
            case header(Story)
            case scenes([SceneBook])
            case code([Instruction])
        }
        private let lock = NSLock()
        private var next: Int
        private var parts: [Piece?]
        private var error: Error?
        private var instructionCount = 0

        init(count: Int) {
            next = count
            parts = Array(repeating: nil, count: count + 1)
        }

        func takeJob() -> Int? {
            lock.withLock {
                guard next >= 0, error == nil else { return nil }
                defer { next -= 1 }
                return next
            }
        }

        func store(_ piece: Piece, at index: Int) {
            lock.withLock {
                parts[index] = piece
                if case .code(let values) = piece { instructionCount += values.count }
            }
        }

        func fail(_ reason: Error) {
            lock.withLock { error = reason }
        }

        func assemble() throws -> Story {
            if let error { throw error }
            guard case .header(var story) = parts.removeLast(), story.flow != nil else {
                throw MediaPaths.ContentError.invalid
            }
            story.flow?.code.reserveCapacity(instructionCount)
            for i in parts.indices {
                switch parts[i] {
                case .scenes(let scenes): story.scenes.append(contentsOf: scenes)
                case .code(let code): story.flow?.code.append(contentsOf: code)
                default: throw MediaPaths.ContentError.invalid
                }
                parts[i] = nil
            }
            return story
        }
    }
}
