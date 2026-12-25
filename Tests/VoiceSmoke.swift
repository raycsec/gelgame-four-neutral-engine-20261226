import Foundation
import CryptoKit
import Dispatch

// A neutral formant sweep, independent of any recording or project.
@main
enum VoiceSmoke {
    static func reference() -> [Float] {
        let vowel = [(730.0, 1100.0), (360.0, 2200.0), (520.0, 960.0), (570.0, 1770.0)]
        var phase = 0.0
        return (0..<100800).map { n -> Float in
            let t = Double(n) / 24000.0
            let part = Int(t / 0.35)
            let u = t / 0.35 - Double(part)
            let f0 = 193.0 + 19.0 * sin(t * 6.6) + 12.0 * sin(t * 22.0)
            phase += f0 * 2 * Double.pi / 24000
            let v = vowel[part % 4]
            var y = 0.0
            for k in 1...24 {
                let f = Double(k) * f0
                let one = exp(-pow((f - v.0) / 170, 2))
                let two = exp(-pow((f - v.1) / 220, 2))
                let amp = 0.35 / Double(k) + one * 0.29 + two * 0.17
                y += amp * sin(Double(k) * phase)
            }
            return Float(y * 0.29 * min(1.0, u * 19.0) * max(0.0, min(1.0, (0.91-u)*11)))
        }
    }

    @available(macOS 15, *)
    static func checkPlayerCache(root: URL, reference: URL, rendered: Data, archive: URL) throws {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("Reader", isDirectory: true)
        let docs = dir.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        let paths = MediaPaths(documents:docs, packaged:dir.appendingPathComponent("Media"),
                               storage:dir.appendingPathComponent("Support"))
        let serviceFolder = dir.appendingPathComponent("Cache")
        let window = VoiceWindow()
        let client = SpeechWorkshop(metrics:window, root:serviceFolder, capacity:rendered.count + 4)
        let suite = "local.smoke." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let base = MediaPaths.VoiceClip(url:reference,language:.ja)
        var line = try JSONDecoder().decode(Dialogue.self, from:Data(
            #"{"id":"a1","name":"Harbor","zh":"早上好！","ja":"朝","voice":"v1"}"#.utf8))
        let sourceHash = SHA256.hash(data:try Data(contentsOf:reference)).map{ String(format:"%02x",$0) }.joined()
        func request(project:String) -> SpeechCue {
            line.localSpeech = SpeechPermit(project:project,id:line.id,take:"v1",actor:line.audioIdentity,
                                            caption:line.zh,input:line.zh,sourceSHA256:sourceHash)
            return SpeechCue(line:line,project:project,language:.zh)!
        }
        let first = request(project:"book1")
        let second = request(project:"book2")
        client.configure(options:SpeechOptions(defaults:prefs),paths:paths)
        client.finishQueuedWork()
        precondition(client.state == .off && client.lookahead == 0)
        prefs.set(true,forKey:"SpeechLocalMandarin")
        client.configure(options:SpeechOptions(defaults:prefs),paths:paths)
        client.finishQueuedWork()
        precondition(client.state == .absent && client.cached(first,candidates:[base]) == nil)
        try fm.linkItem(at: archive, to: docs.appendingPathComponent(DialogueWeights.archiveName))
        client.configure(options:SpeechOptions(defaults:prefs),paths:paths)
        client.finishQueuedWork()
        precondition(client.state == .detected && client.lookahead == 2)
        try client.checkStorage(for:first, wave:rendered, source:reference)
        guard let url = client.cached(first,candidates:[base]) else { fatalError("no cached voice") }
        let output = try LocalMandarin.mono24k(url)
        precondition(output.count > 12000)
        precondition(client.cached(second,candidates:[base]) == nil, "no cross-title cache reuse")
        let recorded = MediaPaths.VoiceClip(url:reference, language:.zh)
        precondition(client.cached(first,candidates:[recorded,base]) == nil, "recorded Mandarin wins")
        precondition(client.cached(first,candidates:[]) == nil, "missing source must not play")
        try client.checkStorage(for:second, wave:rendered, source:reference)
        precondition(client.cached(first,candidates:[base]) == nil && client.cached(second,candidates:[base]) != nil,
                     "bounded generated voice storage")
        try Data([0,1,2]).write(to:reference,options:.atomic)
        precondition(client.cached(second,candidates:[base]) == nil, "edited original invalidates the entry")
        client.cancel(purge:true,memoryWarning:true)
        client.finishQueuedWork()
        precondition(client.state == .pressure && window.inferenceMilliseconds == nil,
                     "cache read does not invent inference time")
        print("PASS replay and recorded voice priority, title separation, replacement, eviction, memory pressure")
    }

    @available(macOS 15, *)
    static func exercise(_ archive: URL, root: URL, rendered: URL) throws {
        let fm = FileManager.default
        VoiceCompute.mark("Archive and cancellation tests")
        let tiny = root.deletingLastPathComponent().appendingPathComponent("empty.ffmodel")
        try Data([1,2]).write(to: tiny)
        do {
            _ = try DialogueModelInstaller.install(from: tiny, in: root)
            fatalError("accepted truncated file")
        } catch DialogueModelInstaller.Failure.invalid {}
        let poison = root.deletingLastPathComponent().appendingPathComponent("broken.ffmodel")
        try DialogueWeights.header.write(to: poison)
        let handle = try FileHandle(forWritingTo: poison)
        try handle.truncate(atOffset: UInt64(DialogueModelInstaller.archiveSize))
        try handle.close()
        do {
            _ = try DialogueModelInstaller.install(from: poison, in: root)
            fatalError("accepted wrong digest")
        } catch DialogueModelInstaller.Failure.digest {}
        try fm.removeItem(at: poison)
        var checks = 0
        do {
            _ = try DialogueModelInstaller.install(from: archive, in: root) {
                checks += 1
                return checks > 15
            }
            fatalError("ignored cancellation")
        } catch DialogueModelInstaller.Failure.cancelled {}
        precondition(!fm.fileExists(atPath: DialogueModelInstaller.installed(in: root).path))
        VoiceCompute.mark("Resume install")
        let base = try DialogueModelInstaller.install(from: archive, in: root)
        VoiceCompute.mark("Reopen installed model")
        let reopened = try DialogueModelInstaller.install(from: archive, in: root)
        precondition(base == reopened)
        print("PASS manifest, corruption, interrupted and resumed import,", DialogueModelInstaller.entries.count, "files")
        VoiceCompute.mark("Cold model start")
        let start = Date()
        let model = try LocalMandarin(root: base)
        print("Core ML startup", Date().timeIntervalSince(start))
        let source = base.deletingLastPathComponent().appendingPathComponent("source.wav")
        try LocalMandarin.wave(reference()).write(to: source, options: .atomic)
        let mono = try LocalMandarin.mono24k(source)
        precondition(mono.count == 100800)
        do {
            _ = try model.render(reference: mono, text: "测试", seed: 1, cancelled: { true })
            fatalError("ignored cancellation")
        } catch LocalMandarin.Issue.cancelled {}
        do {
            _ = try model.render(reference: [], text: "测试", seed: 1, cancelled: { false })
            fatalError("empty reference")
        } catch is QwenANEError {}
        let text = "今天天气不错，去公园吧。"
        for seed: UInt64 in [314, 410, 451, 19] {
            do {
                let line = try model.render(reference: mono, text: text, seed: seed, cancelled: { false })
                try line.wave.write(to: rendered, options: .atomic)
                let samples = try LocalMandarin.mono24k(rendered)
                precondition(abs(Double(samples.count) - 24000.0 * line.seconds) < 1.0)
                let peak = samples.reduce(Float.zero) { max($0, abs($1)) }
                precondition(line.milliseconds > 0 && peak > 0.02 && peak < 0.96)
                print("PASS Mandarin", seed, line.seconds, "s; inference", line.milliseconds, "ms; peak", peak)
                try checkPlayerCache(root:root, reference:source, rendered:line.wave, archive:archive)
                try LocalMandarin.wave(reference()).write(to:source,options:.atomic)
                return
            } catch LocalMandarin.Issue.rejected { print("Discarded", seed) }
        }
        fatalError("no usable generated audio")
    }

    /// Drive the real production scheduler with a neutral lossless file.
    /// No injected inference or cache methods are used in this test.
    @available(macOS 15, *)
    static func exerciseQueue(archive:URL, root:URL, input:URL, rendered:URL) throws {
        let fm = FileManager.default
        let docs = root.appendingPathComponent("Documents",isDirectory:true)
        let local = root.appendingPathComponent("Content",isDirectory:true)
        let paths = MediaPaths(documents:docs,packaged:local,storage:root.appendingPathComponent("Store"))
        let first = local.appendingPathComponent("Voice/ja/speech.m4a")
        let imported = docs.appendingPathComponent("Voice/zh/speech.m4a")
        for dir in [first.deletingLastPathComponent(), imported.deletingLastPathComponent()] {
            try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        }
        try fm.copyItem(at:input,to:first)
        try fm.linkItem(at:archive,to:docs.appendingPathComponent(DialogueWeights.archiveName))
        let suite = "local.schedule." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        prefs.set(true,forKey:"SpeechLocalMandarin")
        prefs.set("3",forKey:"SpeechPreloadDepth")
        let window = VoiceWindow()
        let service = SpeechWorkshop(metrics:window,root:root)
        service.configure(options:SpeechOptions(defaults:prefs),paths:paths)
        service.finishQueuedWork()
        precondition(service.state == .detected && service.lookahead == 3 && window.diagnosticText.isEmpty)
        let original = try Data(contentsOf:first)
        let digest = SHA256.hash(data:original).map { String(format:"%02x",$0) }.joined()
        var line = try JSONDecoder().decode(Dialogue.self,from:Data(
            #"{"id":"a1","name":"Pilot","zh":"今天天气不错，去公园吧。","ja":"今日は","voice":"speech"}"#.utf8))
        func request(_ project:String,_ hash:String) -> SpeechCue {
            line.localSpeech = SpeechPermit(project:project,id:line.id,take:"speech",actor:line.audioIdentity,
                                           caption:line.zh,input:line.zh,sourceSHA256:hash)
            return SpeechCue(line:line,project:project,language:.zh)!
        }
        let stale = request("test",String(repeating:"0",count:64))
        let options = paths.clips("speech",preferred:.zh)
        precondition(options.count == 1 && options[0].language == .ja)
        service.schedule([stale],current:nil,paths:paths)
        service.finishQueuedWork()
        precondition(service.cached(stale,candidates:options) == nil && window.diagnosticText.isEmpty)
        for index in 0..<3 {
            let cue = request("harbor" + String(index),digest)
            service.schedule([cue],current:nil,paths:paths)
            service.finishQueuedWork()
            guard let url = service.cached(cue,candidates:options) else {
                print("Queue result",service.state)
                continue
            }
            guard let latency = window.inferenceMilliseconds, latency > 0 else { fatalError("no inference timing") }
            let generated = try Data(contentsOf:url)
            let mono = try LocalMandarin.mono24k(url)
            precondition(mono.count > 18000)
            try generated.write(to:rendered,options:.atomic)
            window.schedule([cue],paths:paths) { entry, choices in service.cached(entry,candidates:choices) }
            window.waitForScheduledReads()
            precondition(window.take(url) == generated && window.hitPercent == 100)
            precondition(window.diagnosticText.count == 2)
            service.schedule([],current:cue,paths:paths)
            service.finishQueuedWork()
            precondition(window.inferenceMilliseconds == latency, "replay must not invoke inference")
            try fm.copyItem(at:first,to:imported)
            let preferred = paths.clips("speech",preferred:.zh)
            precondition(preferred.first?.url.standardizedFileURL == imported.standardizedFileURL)
            precondition(service.cached(cue,candidates:preferred) == nil)
            service.schedule([cue],current:nil,paths:paths)
            service.finishQueuedWork()
            precondition(window.inferenceMilliseconds == latency)
            prefs.set(false,forKey:"SpeechLocalMandarin")
            service.configure(options:SpeechOptions(defaults:prefs),paths:paths)
            service.finishQueuedWork()
            precondition(window.inferenceMilliseconds == nil && service.cached(cue,candidates:options) == nil)
            print("PASS scheduled ALAC to Mandarin, cache and HUD, import priority, no repeated inference",latency)
            return
        }
        fatalError("no queued result")
    }

    static func main() throws {
        guard #available(macOS 15, *) else { fatalError("need Core ML state support") }
        setbuf(stdout, nil)
        let args = CommandLine.arguments
        if args.count==5 {
            try exerciseQueue(archive:URL(fileURLWithPath:args[1]),root:URL(fileURLWithPath:args[2],isDirectory:true),
                              input:URL(fileURLWithPath:args[3]),rendered:URL(fileURLWithPath:args[4]))
            return
        }
        try exercise(URL(fileURLWithPath: args[1]), root: URL(fileURLWithPath: args[2], isDirectory: true),
                     rendered: URL(fileURLWithPath: args[3]))
    }
}
