import Foundation
import CryptoKit
#if os(iOS)
import os
#endif

/// The mixer only looks up completed files. Token generation, model loading,
/// hashing, resampling and eviction are all confined to this utility queue.
final class SpeechWorkshop: @unchecked Sendable {
    enum Availability: Equatable {
        case off, unsupported, absent, detected, checking, ready, constrained, invalid, storage, pressure
    }

    struct Request: Sendable {
        let cue: SpeechCue
        let key: String

        init?(_ cue: SpeechCue) {
            guard cue.language == .zh, let permit = cue.permit else { return nil }
            self.cue = cue
            let values = ["zh-r1", DialogueWeights.fingerprint, permit.project, cue.id, cue.actor,
                          cue.take, cue.text, permit.input, permit.sourceSHA256]
            var h = SHA256()
            for value in values {
                let bytes = Data(value.utf8)
                h.update(data: Data(String(bytes.count).utf8))
                h.update(data: Data([0]))
                h.update(data: bytes)
            }
            key = h.finalize().map { String(format:"%02x", $0) }.joined()
        }
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "reader.local.dialogue", qos: .utility, autoreleaseFrequency: .workItem)
    private weak var metrics: VoiceWindow?
    private let root: URL
    private let capacity: Int

    // Protected by lock. Nothing holding the lock calls the model or the disk.
    private var availability = Availability.off
    private var enabled = false
    private var limit = 2
    private var ticket: UInt64 = 0
    private var session: UInt64 = 0
    private var wanted: Set<SpeechPermit> = []

    // Queue-confined, including ownership of all MLModel / AVAudioFile instances.
    private var synthesizer: AnyObject?
    private var installedRoot: URL?
    private var unavailable: Set<String> = []
    private var counted: [URL: Int] = [:]
    private var recent: [URL] = []
    private var byteCount = 0
    private var indexed = false
    private var idle: DispatchWorkItem?
    private var idleRevision: UInt64 = 0
    private var lastWarning: TimeInterval?

    init(metrics: VoiceWindow, root: URL? = nil, capacity: Int = 96 << 20) {
        self.metrics = metrics
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let directory = root ?? caches ?? FileManager.default.temporaryDirectory
        self.root = directory.appendingPathComponent("OfflineDialogue", isDirectory: true)
        self.capacity = capacity
    }

    private func locked<T>(_ f: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return f()
    }

    var state: Availability { locked { availability } }
    var lookahead: Int { locked { enabled ? limit : 0 } }
    private var rendered: URL { root.appendingPathComponent("Spoken", isDirectory: true) }
    private var models: URL { root.appendingPathComponent("Weights", isDirectory: true) }
    private func file(_ key: String, recording: URL) -> URL? {
        // Keep the mixer path metadata-only. Replacing an original in Files
        // invalidates its cache without hashing audio on the control queue.
        guard let stat = try? FileManager.default.attributesOfItem(atPath:recording.path),
              let size = stat[.size] as? NSNumber,
              let changed = stat[.modificationDate] as? Date,
              let inode = stat[.systemFileNumber] as? NSNumber else { return nil }
        let version = [key, String(size.uint64Value), String(inode.uint64Value),
                       String(changed.timeIntervalSince1970.bitPattern)].joined(separator: "|")
        let versioned = SHA256.hash(data: Data(version.utf8)).map { String(format: "%02x", $0) }.joined()
        return rendered.appendingPathComponent(versioned + ".wav")
    }

    func configure(options: SpeechOptions, paths: MediaPaths) {
        let status: Availability
        if !options.enabled { status = .off }
        else if #available(iOS 18.0, macOS 15.0, *) { status = .checking }
        else { status = .unsupported }
        let stamp = locked { () -> UInt64 in
            session &+= 1
            ticket &+= 1
            wanted.removeAll()
            enabled = status == .checking
            availability = status
            limit = options.lookahead
            return session
        }
        queue.async { [weak self] in
            guard let self, self.locked({ self.session == stamp }) else { return }
            self.unavailable.removeAll()
            guard status == .checking else {
                self.unload()
                self.metrics?.clearInference()
                return
            }
            let archive = self.archive(in: paths)
            if archive == nil {
                self.unload()
                self.installedRoot = nil
                self.metrics?.clearInference()
                // A removed model should not keep a private, unusable second copy.
                if options.enabled {
                    for name in [DialogueWeights.fingerprint, DialogueWeights.fingerprint + ".importing"] {
                        let owned = self.models.appendingPathComponent(name, isDirectory: true)
                        if FileManager.default.fileExists(atPath: owned.path) {
                            try? FileManager.default.removeItem(at: owned)
                        }
                    }
                }
            }
            self.locked {
                if self.session == stamp { self.availability = archive == nil ? .absent : .detected }
            }
        }
    }

    private func archive(in paths: MediaPaths) -> URL? {
        let key = DialogueWeights.archiveName
        return paths.asset("Models/" + key, roots: [paths.documents]) ?? paths.asset(key, roots: [paths.documents])
    }

    /// The control queue never waits for synthesis. Only play a cached result if
    /// this exact line still opts in and no imported/bundled recording supersedes it.
    func cached(_ cue: SpeechCue?, candidates: [MediaPaths.VoiceClip]) -> URL? {
        guard let cue, cue.language == .zh, let take = candidates.first, take.language == .ja,
              locked({ enabled && availability != .absent && availability != .invalid }),
              let request = Request(cue), let url = file(request.key, recording:take.url) else { return nil }
        guard let stat = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              stat.isRegularFile == true, let bytes = stat.fileSize, (44...1_200_044).contains(bytes) else { return nil }
        queue.async { [weak self] in self?.remember(url, size: bytes) }
        return url
    }

    func cancel(purge: Bool, memoryWarning: Bool = false) {
        locked {
            ticket &+= 1
            wanted.removeAll()
            if memoryWarning && enabled { availability = .pressure }
        }
        if purge {
            queue.async { [weak self] in
                self?.unload()
                if memoryWarning { self?.lastWarning = ProcessInfo.processInfo.systemUptime }
            }
        }
    }

    /// Advancing by one page should not kill the previous page's first prediction.
    /// Keep an in-flight result only if the corresponding line is still wanted.
    func schedule(_ future: [SpeechCue], current: SpeechCue?, paths: MediaPaths) {
        let depth = lookahead
        guard depth > 0 else { return }
        let requested = future.filter { $0.permit != nil }
        var work = Array(requested.prefix(depth))
        if let current, current.permit != nil, !work.contains(current) { work.append(current) }
        let plan = work
        let rev = locked { () -> (UInt64, UInt64) in
            ticket &+= 1
            wanted = Set(plan.compactMap(\.permit))
            return (session, ticket)
        }
        guard !plan.isEmpty, state != .absent && state != .invalid else { return }
        queue.async { [weak self] in
            guard let self, self.locked({ self.ticket == rev.1 && self.session == rev.0 && self.enabled }) else { return }
            if let at = self.lastWarning, ProcessInfo.processInfo.systemUptime - at < 90 {
                self.locked { if self.session == rev.0 { self.availability = .pressure } }
                return
            }
            if #available(iOS 18.0, macOS 15.0, *) {
                for cue in plan {
                    guard self.locked({ self.ticket == rev.1 }), let request = Request(cue) else { return }
                    autoreleasepool {
                        self.generate(request, paths: paths, session: rev.0)
                    }
                }
            }
        }
    }

    private func unload() {
        idle?.cancel()
        idle = nil
        idleRevision &+= 1
        synthesizer = nil
    }

    private func armUnload() {
        idle?.cancel()
        idleRevision &+= 1
        let revision = idleRevision
        let work = DispatchWorkItem { [weak self] in
            if let self, self.idleRevision == revision { self.unload() }
        }
        idle = work
        queue.asyncAfter(deadline: .now() + 60, execute: work)
    }

    @available(iOS 18.0, macOS 15.0, *)
    private func generate(_ request: Request, paths: MediaPaths, session stamp: UInt64) {
        guard let permit = request.cue.permit, !unavailable.contains(request.key) else { return }
        func cancelled() -> Bool {
            !locked { enabled && session == stamp && wanted.contains(permit) }
        }
        func report(_ state: Availability) {
            locked { if session == stamp && enabled { availability = state } }
        }
        guard !cancelled() else { return }
        let candidates = paths.clips(permit.take, preferred: .zh)
        guard let take = candidates.first, take.language == .ja else { return }
        guard let result = file(request.key, recording:take.url) else { return }
        if let n = try? result.resourceValues(forKeys: [.fileSizeKey]).fileSize, n > 44 {
            remember(result, size: n)
            return
        }
        guard let package = archive(in: paths) else { report(.absent); return }
        if locked({ availability == .invalid || availability == .storage }) { return }
        let process = ProcessInfo.processInfo
        guard !process.isLowPowerModeEnabled, process.thermalState != .serious,
              process.thermalState != .critical else { report(.constrained); return }
        // Insufficient available memory should not jeopardize an active checkpoint.
        #if os(iOS) && !targetEnvironment(simulator)
        guard synthesizer != nil || os_proc_available_memory() >= (2 << 30) else {
            report(.pressure)
            return
        }
        #endif
        do {
            guard let size = try take.url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  (1...8_388_608).contains(size) else { return }
            let data = try Data(contentsOf: take.url)
            let digest = SHA256.hash(data: data).map { String(format:"%02x", $0) }.joined()
            guard digest == permit.sourceSHA256 else { return }
            let pcm = try LocalMandarin.mono24k(take.url)
            guard !cancelled(), result == file(request.key, recording:take.url) else { return }
            let model: LocalMandarin
            if let ready = synthesizer as? LocalMandarin {
                model = ready
            } else {
                report(.checking)
                let base: URL
                if let cached = installedRoot, FileManager.default.fileExists(atPath:cached.path) {
                    base = cached
                } else {
                    base = try DialogueModelInstaller.install(from: package, in: models, cancelled: cancelled)
                    installedRoot = base
                }
                guard !cancelled() else { return }
                model = try LocalMandarin(root: base)
                synthesizer = model
                armUnload()
            }
            guard !cancelled() else { return }
            report(.ready)
            let seed = UInt64(request.key.prefix(16), radix: 16) ?? 314
            let audio = try model.render(reference: pcm, text: permit.input, seed: seed, cancelled: cancelled)
            guard !cancelled() else { return }
            try commit(audio.wave, to: result)
            guard !cancelled() else { return }
            metrics?.recordInference(milliseconds: audio.milliseconds)
            armUnload()
        } catch DialogueModelInstaller.Failure.cancelled {
            return
        } catch LocalMandarin.Issue.cancelled {
            return
        } catch DialogueModelInstaller.Failure.noSpace {
            report(.storage)
        } catch is DialogueModelInstaller.Failure {
            unavailable.insert(request.key)
            report(.invalid)
        } catch LocalMandarin.Issue.rejected {
            unavailable.insert(request.key)
        } catch {
            unavailable.insert(request.key)
            if synthesizer == nil { installedRoot = nil; report(.invalid) }
        }
    }

    private func remember(_ url: URL, size: Int) {
        guard indexed else { return }
        if let old = counted[url] { byteCount -= old }
        byteCount += size
        counted[url] = size
        recent.removeAll { $0 == url }
        recent.append(url)
    }

    /// Rebuild the bounded LRU lazily. Only private generated WAVs are evicted.
    private func commit(_ data: Data, to url: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: rendered, withIntermediateDirectories: true)
        if !indexed {
            let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
            let list = try files.contentsOfDirectory(at: rendered, includingPropertiesForKeys: Array(keys))
            let rows: [(URL, Int, Date)] = list.compactMap { item in
                guard item.lastPathComponent.range(of: "^[0-9a-f]{64}[.]wav$", options: .regularExpression) != nil,
                      let stat = try? item.resourceValues(forKeys: keys), stat.isRegularFile == true,
                      let size = stat.fileSize else { return nil }
                return (item, size, stat.contentModificationDate ?? .distantPast)
            }
            indexed = true
            for row in rows.sorted(by: { $0.2 < $1.2 }) { remember(row.0, size: row.1) }
        }
        guard data.count <= capacity else { throw DialogueModelInstaller.Failure.noSpace }
        while byteCount + data.count > capacity, let oldest = recent.first {
            if files.fileExists(atPath: oldest.path) { try files.removeItem(at: oldest) }
            byteCount -= counted.removeValue(forKey: oldest) ?? 0
            recent.removeFirst()
        }
        try data.write(to: url, options: .atomic)
        remember(url, size: data.count)
    }

    #if VOICE_DIAGNOSTICS && os(macOS)
    func checkStorage(for cue: SpeechCue, wave: Data, source: URL) throws {
        guard let request = Request(cue), let url = file(request.key,recording:source) else {
            throw DialogueModelInstaller.Failure.invalid
        }
        try queue.sync { try commit(wave,to:url) }
    }

    func finishQueuedWork() { queue.sync {} }
    #endif
}
