import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// The studio writes a permit only for isolated, individually matched dialogue.
/// An edited caption, actor or recording invalidates it. Unmarked dialogue,
/// breaths, crowd voices, cries, mixed takes and effects use the original audio.
struct SpeechPermit: Decodable, Hashable, Sendable {
    let project: String
    let id: String
    let take: String
    let actor: String
    let caption: String
    let input: String
    let sourceSHA256: String

    func matches(_ line: Dialogue, project active: String) -> Bool {
        guard project == active, Story.validID(project), id == line.id, !id.isEmpty,
              take == line.voice, !take.isEmpty, actor == line.audioIdentity, !actor.isEmpty,
              line.ja?.clean != nil, line.zh == caption, (1...72).contains(input.count),
              input.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }),
              !input.contains("<"), !input.contains(">"),
              sourceSHA256.utf8.count == 64 else { return false }
        return sourceSHA256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// Route preview, playback and replay all use this same identity.
struct SpeechCue: Equatable, Sendable {
    let id: String
    let take: String
    let actor: String
    let text: String
    let language: VoiceLanguage
    let permit: SpeechPermit?

    init?(line: Dialogue, project: String, language: VoiceLanguage) {
        guard let key = line.voice?.clean else { return nil }
        id = line.id
        take = key
        actor = line.audioIdentity
        text = line.zh
        self.language = language
        if language == .zh, let entry = line.localSpeech, entry.matches(line, project: project) {
            permit = entry
        } else {
            permit = nil
        }
    }
}

extension ReaderCore {
    /// Inspect the existing route on a copy. Stop before an unmade decision,
    /// a change of scene, or a terminal. Nothing is appended to the backlog.
    func upcomingSpeech(_ options: Preferences, limit: Int, lookahead: Int = 12) -> [SpeechCue] {
        guard limit > 0, lookahead > 0, !awaitingChoice, !finished, let chapter = scene?.id else { return [] }
        var preview = self
        var requests: [SpeechCue] = []
        for _ in 0..<min(lookahead,32) {
            do { try preview.advance() } catch { break }
            guard !preview.finished, !preview.awaitingChoice, preview.scene?.id == chapter,
                  let line = preview.current else { break }
            let actor = line.audioIdentity
            guard options.effectiveVolume(actor,channel:line.voiceChannel,
                                          independent:index.story.theme?.mix?.independentChannels == true) > 0,
                  let cue = SpeechCue(line: line, project: preview.index.story.projectID,
                                      language: options.language(for: actor)) else { continue }
            requests.append(cue)
            if requests.count >= min(limit,6) { break }
        }
        return requests
    }
}

/// Bounded audio byte cache. No players, file handles or decoded PCM are
/// kept alive. All disk I/O runs off the main and audio render threads.
final class VoiceWindow: @unchecked Sendable {
    struct Version: Equatable {
        let url: URL
        let size: Int
        let inode: UInt64
        #if canImport(Darwin)
        private let device: Int64
        private let writtenSeconds, writtenNanos, changeSeconds, changeNanos: Int
        #else
        private let modified: Date
        #endif
        init?(_ url: URL, ceiling: Int) {
            #if canImport(Darwin)
            // Files.app may replace or edit a voice while preserving mtime.
            // Observe the status change clock too, without reading audio on a hit.
            var info = stat()
            guard url.isFileURL, url.withUnsafeFileSystemRepresentation({ path in
                guard let path else { return false }
                return lstat(path,&info) == 0
            }), info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
               let bytes = Int(exactly:info.st_size), bytes > 0, bytes <= ceiling else { return nil }
            self.url = url
            size = bytes
            device = Int64(info.st_dev)
            inode = UInt64(info.st_ino)
            writtenSeconds = Int(info.st_mtimespec.tv_sec)
            writtenNanos = Int(info.st_mtimespec.tv_nsec)
            changeSeconds = Int(info.st_ctimespec.tv_sec)
            changeNanos = Int(info.st_ctimespec.tv_nsec)
            #else
            guard url.isFileURL,
                  let attributes = try? FileManager.default.attributesOfItem(atPath:url.path),
                  let length = attributes[.size] as? NSNumber,
                  let date = attributes[.modificationDate] as? Date,
                  length.intValue > 0, length.intValue <= ceiling else { return nil }
            self.url = url
            size = length.intValue
            modified = date
            inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            #endif
        }
    }
    private struct Entry {
        let version: Version
        let data: Data
        var tick: UInt64
    }
    private let lock = NSLock()
    private let worker = DispatchQueue(label:"reader.speech.preload",qos:.utility)
    private let byteLimit: Int
    private let itemLimit: Int
    private var ledger: [URL:Entry] = [:]
    private var total = 0
    private var serial: UInt64 = 0
    private var generation: UInt64 = 0
    private var reads = 0
    private var hits = 0
    private var requests = 0
    private var lastDuration: Double?

    var inferenceMilliseconds: Double? { locked { lastDuration } }
    func recordInference(milliseconds: Double) {
        guard milliseconds.isFinite && milliseconds > 0 else { return }
        locked { lastDuration = milliseconds }
    }
    func clearInference() { locked { lastDuration = nil } }
    func clearSessionMetrics() {
        locked {
            lastDuration = nil
            hits = 0
            requests = 0
        }
    }

    /// No percentage before the first actual read. Model loading, failed
    /// inferences and cache lookups never replace the last successful timing.
    var diagnosticText: [String] {
        var fields: [String] = []
        if let percent = hitPercent { fields.append("语音缓存 " + String(percent) + "%") }
        if let ms = inferenceMilliseconds {
            fields.append(ms < 1000 ? String(format: "推理 %.1f ms", ms) : String(format: "推理 %.2f s", ms / 1000))
        }
        return fields
    }

    var hitPercent: Int? {
        locked { requests > 0 ? Int((Double(hits) * 100 / Double(requests)).rounded()) : nil }
    }

    init(bytes: Int = 6 * 1024 * 1024, clips: Int = 8) {
        byteLimit = max(1,bytes)
        itemLimit = max(1,clips)
    }

    private func locked<T>(_ task: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return task()
    }
    var stats: (clips:Int, bytes:Int, reads:Int, hits:Int) {
        locked { (ledger.count,total,reads,hits) }
    }
    private func discard(_ key:URL) {
        if let old = ledger.removeValue(forKey:key) { total -= old.data.count }
    }
    func cancel(purge: Bool = false) {
        locked {
            generation &+= 1
            if purge {
                ledger.removeAll()
                total = 0
            }
        }
    }

    /// A paused time-pitch node can fail to resume after an audio route
    /// change. Keep only the original compressed take. Recovery never
    /// increments playback cache counters or runs on the render thread.
    func retainedTake(_ source: Version) -> Data? {
        guard source.size <= 2 * 1024 * 1024 else { return nil }
        // An already retained copy of the exact source is still valid when
        // the file has since been replaced in Files.
        if let bytes = locked({ () -> Data? in
            guard let entry = ledger[source.url], entry.version == source else { return nil }
            return entry.data
        }) { return bytes }
        guard source == Version(source.url,ceiling:source.size),
              let file=try? FileHandle(forReadingFrom:source.url) else { return nil }
        defer { try? file.close() }
        guard let data=try? file.read(upToCount:source.size), data.count == source.size,
              source == Version(source.url,ceiling:source.size) else { return nil }
        return data
    }

    /// Call on the player control queue. A miss falls through to ordinary
    /// file playback immediately, even when the worker is opening this file.
    func take(_ key: URL) -> Data? {
        guard let prior = locked({ () -> Version? in
            requests += 1
            return ledger[key]?.version
        }) else { return nil }
        let fresh = Version(key,ceiling:byteLimit)
        return locked {
            guard var entry = ledger[key], entry.version == prior else { return nil }
            guard prior == fresh else { discard(key); return nil }
            serial &+= 1
            entry.tick = serial
            ledger[key] = entry
            hits += 1
            return entry.data
        }
    }

    func schedule(_ list: [SpeechCue], paths: MediaPaths,
                  preferred: (@Sendable (SpeechCue, [MediaPaths.VoiceClip]) -> URL?)? = nil) {
        let ticket = locked { () -> UInt64 in
            generation &+= 1
            return generation
        }
        guard !list.isEmpty else { return }
        worker.async { [weak self] in
            guard let self else { return }
            for cue in list.prefix(self.itemLimit) {
                guard self.locked({ self.generation == ticket }) else { return }
                let choices = paths.clips(cue.take, preferred:cue.language)
                guard let url = preferred?(cue, choices) ?? choices.first?.url else { continue }
                self.warm(url, ticket: ticket)
            }
        }
    }

    private func warm(_ key:URL,ticket:UInt64) {
        guard let version = Version(key,ceiling:min(byteLimit,2*1024*1024)) else { return }
        let needed = locked { generation == ticket && ledger[key]?.version != version }
        guard needed, let data = try? Data(contentsOf:key),
              data.count == version.size, Version(key,ceiling:byteLimit) == version else { return }
        locked {
            guard generation == ticket else { return }
            discard(key)
            while total + data.count > byteLimit || ledger.count >= itemLimit {
                guard let oldest = ledger.min(by: { $0.value.tick < $1.value.tick })?.key else { return }
                discard(oldest)
            }
            serial &+= 1
            ledger[key] = Entry(version:version,data:data,tick:serial)
            total += data.count
            reads += 1
        }
    }
    #if !os(iOS)
    /// For deterministic command-line checks only.
    func waitForScheduledReads() { worker.sync {} }
    #endif
}

