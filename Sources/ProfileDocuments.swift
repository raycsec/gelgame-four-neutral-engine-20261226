import Foundation

/// Only human-editable copies live under Documents. Live checkpoints use a private directory.
struct ProfileDocuments: Sendable {
    enum Issue: LocalizedError {
        case invalid, foreign, changed, incomplete, tooLarge, duplicate, unsupported, occupied

        var errorDescription: String? {
            switch self {
            case .invalid: return "文件格式或数值有误，原文件和当前进度均已保留。"
            case .foreign: return "这份文件属于另一部作品。"
            case .changed: return "设置文件已在别处修改。重新载入设置后再试。"
            case .incomplete: return "文件尚未写完或已损坏，请重新选取完整的文件。"
            case .tooLarge: return "单条记录超过读取上限。"
            case .duplicate: return "备份中存在重复的存档位置。"
            case .unsupported: return "此文件的格式版本暂不受支持。"
            case .occupied: return "原位置已有文件，未覆盖任何存档。"
            }
        }
    }

    let project: String
    let root: URL
    let readerFeatures: ReaderFeatures
    var settingsURL: URL { root.appendingPathComponent("设置.json") }
    var exports: URL { root.appendingPathComponent("存档", isDirectory: true) }
    private let documents: URL

    init(paths: MediaPaths, project: String, readerFeatures: ReaderFeatures = ReaderFeatures()) throws {
        guard Story.validID(project), project != ".", project != ".." else { throw Issue.invalid }
        self.project = project
        self.readerFeatures = readerFeatures
        documents = paths.documents.standardizedFileURL
        root = documents.appendingPathComponent("游戏数据", isDirectory: true)
            .appendingPathComponent(project, isDirectory: true)
    }

    func prepare() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: documents, withIntermediateDirectories: true)
        for folder in [root.deletingLastPathComponent(), root, exports] {
            if !fm.fileExists(atPath: folder.path) {
                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            let info = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else { throw Issue.invalid }
        }
        let guide = root.appendingPathComponent("使用说明.txt")
        if !fm.fileExists(atPath: guide.path) {
            try Self.access(guide, writing: true) { url in
                guard !fm.fileExists(atPath: url.path) else { return }
                try Data(notes.utf8).write(to: url, options: [.withoutOverwriting])
            }
        }
    }

    /// File coordination may suspend. Call only on a background queue.
    static func access<T>(_ url: URL, writing: Bool, _ body: (URL) throws -> T) throws -> T {
        #if os(iOS) || os(macOS)
        let coordinator = NSFileCoordinator()
        var result: Result<T, Error>?
        var problem: NSError?
        if writing {
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &problem) { value in
                result = Result { try body(value) }
            }
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &problem) { value in
                result = Result { try body(value) }
            }
        }
        if let problem { throw problem }
        guard let result else { throw Issue.incomplete }
        return try result.get()
        #else
        return try body(url)
        #endif
    }

    private struct Document: Codable {
        let format: Int
        let project: String
        let settings: Preferences
    }

    struct Selection: Sendable {
        let value: Preferences
        let bytes: Data
    }

    func encode(_ preferences: Preferences, flags: [Int: Bool]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let full = preferences.expanded(flags: flags, features: readerFeatures)
        return try encoder.encode(Document(format: 1, project: project, settings: full))
    }

    private func read(_ url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else { throw Issue.invalid }
        guard let size = attrs.fileSize, size <= 4 * 1024 * 1024 else { throw Issue.tooLarge }
        return try Data(contentsOf: url)
    }

    /// Use known-good preferences when the document is absent. Preserve malformed edits for repair.
    func load(defaults: Preferences, flags: [Int: Bool], japanese: Bool) throws -> Selection {
        try prepare()
        let existing: Data? = FileManager.default.fileExists(atPath: settingsURL.path)
            ? try Self.access(settingsURL, writing: false) { try read($0) } : nil
        guard let existing else {
            let bytes = try publish(defaults, flags: flags, replacing: nil)
            return Selection(value: defaults.configured(for:readerFeatures), bytes: bytes)
        }
        guard let doc = try? JSONDecoder().decode(Document.self, from: existing) else { throw Issue.invalid }
        guard doc.format == 1 else { throw Issue.unsupported }
        guard doc.project == project else { throw Issue.foreign }
        var value = doc.settings
        try value.checkDocument(flags: flags, features:readerFeatures)
        value = value.configured(for:readerFeatures)
        value.sanitize(hasJapanese: japanese)
        return Selection(value: value, bytes: existing)
    }

    /// Compare and replace within the same coordinated access. A stale game session
    /// never overwrites a newer edit from the Files app or a text editor.
    func publish(_ prefs: Preferences, flags: [Int: Bool], replacing base: Data?) throws -> Data {
        try prepare()
        let bytes = try encode(prefs, flags: flags)
        return try Self.access(settingsURL, writing: true) { url in
            guard try read(url) == base else { throw Issue.changed }
            if bytes != base { try bytes.write(to: url, options: .atomic) }
            return bytes
        }
    }

    private var notes: String {
        var help = [readerFeatures.independentConfirmations == nil
            ? "quickConfirmations    快速档的 save、overwrite、load 默认关闭确认。在游戏中调整同名操作会同步此处"
            : "quickConfirmations    save 控制快速写入和快速覆盖，load 控制快速读取。两项均独立于普通存读"]
        if readerFeatures.resumeAfterChoice != nil {
            help.append("gameSwitches.resumeAutomatic、resumeSkip    选择后是否继续自动阅读或按钮快进")
        }
        if readerFeatures.animations != nil {
            help.append("gameSwitches.animations    是否从下一段开始播放动画")
        }
        if readerFeatures.fades != nil {
            help.append("gameSwitches.fades    是否使用画面淡入淡出")
        }
        if readerFeatures.messageStyle != nil {
            help.append("gameValues.textPreset    原作文字速度 1 至 10 的整数，默认 7，第 10 档立即显示。自定时删去 textPreset，改用 textMS（每字 0 至 100 毫秒）。两项只能保留一项。autoMS 为配音结束后等待的毫秒数，范围 0 至 8500。")
        }
        if readerFeatures.countdown {
            help.append("gameSwitches.countdown    是否显示原作倒数提示。默认关闭。提示只出现在阅读界面，存图不包含提示。")
        }
        return """
    游戏数据

    进入 iOS「文件」的「我的 iPhone」或「我的 iPad」，在本应用的「游戏数据」中找到当前作品。
    先把游戏切到后台，用支持 JSON 的编辑器打开「设置.json」。保存后回到游戏，或在资源管理中重新载入。
    请用 UTF-8 保存，保留 format、project、引号和英文标点。数字与 true、false 不加引号。
    格式错误时游戏保留上次有效设置，不会覆盖你编辑的文件。移走该文件再回游戏可重新生成。
    更改画面输出、帧率、MetalFX、HDR 和性能显示请用系统「设置」内的应用页面。

    settings
    subtitles    zh 中文、ja 日文、both 双语
    voice    ja 日语原声、zh 中文录音。缺少中文录音时用原声
    textSize    字号 16 至 32
    face    song 宋体、hei 黑体、rounded 圆体
    useMarginText    true 边栏台词、false 画内台词
    speed    语音和自动播放速度 0.5 至 2
    volume、musicVolume、effectVolume    配音、配乐、音效音量，均为 0 至 1
    perSpeaker    每位角色的语言。actorGains 是独立音量。pitchOffsets 的调音单位为半音，范围 -4 至 4
    channelGains  原作配音声道 1 至 255 分别保存音量，取值 0 至 1。声道 0 使用 gameValues.others。actorGains 保留单独的角色微调。
    swipes、doubleTapAuto、holdSkip、skipUnread、haptics    滑动、双击自动、长按快进、跳过未读、触觉反馈
    gameSwitches    配音、字幕、操作和画面开关。gameValues 中 textMS、autoMS、insertMS 均为毫秒
    gameValues      margin 和 overlay 分别对应边栏和叠加。Frame 调底板，Border 调外框，Controls 调按钮
    decisions    选项预设。0 为第一项，1 为第二项，-1 为每次询问
    confirmations    各操作是否询问。toggles 是本作品的画面开关
    \(help.joined(separator:"\n"))
    installedFont    已选本机字体的 PostScript 名称。设备缺少该字体时沿用 face，选择内置字体可清除此项

    存档
    进入「资源管理」选择「导出存档」。复制存档文件夹中的 .vnsave 文件到另一设备或其他安全位置。
    在同一作品选择「导入存档」。导入只增加档位，保留当前进度和原有存档。最新进度和快速存档也会转成可读档位。
    「设置.json」需另行复制。升级前请将这两类文件备份到本应用文件夹之外。删除应用也可能删除应用内文件。
    """
    }
}

/// All mutations are isolated to a serial worker, independent of the checkpoint queue.
/// One short burst of slider updates results in a single coordinated write.
final class SettingsFile: @unchecked Sendable {
    private let queue = DispatchQueue(label: "reader.files.preferences", qos: .utility)
    private let docs: ProfileDocuments
    private let flags: [Int: Bool]
    private let japanese: Bool
    private var baseline: Data?
    private var revision: UInt64 = 0
    private var pending: Preferences?

    init(_ docs: ProfileDocuments, flags: [Int: Bool], japanese: Bool) {
        self.docs = docs
        self.flags = flags
        self.japanese = japanese
    }

    func open(_ fallback: Preferences) async throws -> Preferences {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    if pending != nil { try commit() }
                    let selection = try docs.load(defaults: fallback, flags: flags, japanese: japanese)
                    baseline = selection.bytes
                    continuation.resume(returning: selection.value)
                } catch ProfileDocuments.Issue.changed {
                    // An external edit raced the debounce. It wins if it is a valid document.
                    pending = nil
                    do {
                        let selection = try docs.load(defaults: fallback, flags: flags, japanese: japanese)
                        baseline = selection.bytes
                        continuation.resume(returning: selection.value)
                    } catch { continuation.resume(throwing: error) }
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func commit() throws {
        guard let pending, let baseline else { return }
        self.pending = nil
        self.baseline = try docs.publish(pending, flags: flags, replacing: baseline)
    }

    func flushPending() {
        queue.async { [self] in
            guard pending != nil else { return }
            do { try commit() }
            catch ProfileDocuments.Issue.changed { pending = nil }
            catch { /* The private copy remains available on a failed write. */ }
        }
    }

    func submit(_ value: Preferences,
                onError: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            pending = value
            revision &+= 1
            let ticket = revision
            queue.asyncAfter(deadline: .now() + 0.24) { [self] in
                guard ticket == revision else { return }
                do { try commit() }
                catch { onError(error.localizedDescription) }
            }
        }
    }
}

