#if canImport(CoreML) && canImport(Accelerate) && canImport(AVFoundation)
import Foundation
import AVFoundation
import CoreML

@available(iOS 18.0, macOS 15.0, *)
final class LocalMandarin {
    struct Result {
        let wave: Data
        let milliseconds: Double
        let seconds: Double
    }

    enum Issue: Error { case format, invalid, cancelled, rejected }
    private let speaker: MandarinSpeaker
    private let engine: QwenANEEngine

    /// Call only on the private synthesis queue, with a verified model tree.
    init(root: URL) throws {
        speaker = try MandarinSpeaker(base: root)
        engine = try QwenANEEngine(modelsDirectory: root)
        guard engine.speakerDimension == 1024 else { throw Issue.invalid }
        // Each line derives a distinct speaker vector. A cached prefix would
        // keep per-voice KV blocks in memory without serving later lines.
        engine.options.prefixCache = false
        engine.options.sampling = QwenSampling(temperature: 0.75, topK: 42, repetition: 1.07)
    }

    static func mono24k(_ url: URL) throws -> [Float] {
        let input = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let source = input.processingFormat
        guard (8_000...192_000).contains(source.sampleRate), (1...2).contains(source.channelCount),
              input.length > 0, Double(input.length) <= source.sampleRate * 15,
              let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(input.length)) else {
            throw Issue.format
        }
        try input.read(into: buffer)
        guard buffer.frameLength > 0 else { throw Issue.format }
        let output: AVAudioPCMBuffer
        if source.sampleRate == 24_000 && source.channelCount == 1 {
            output = buffer
        } else {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1),
                  let converter = AVAudioConverter(from: source, to: format),
                  let resampled = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 361_024) else {
                throw Issue.format
            }
            converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            var sent = false
            var error: NSError?
            let status = converter.convert(to: resampled, error: &error) { _, status in
                if sent { status.pointee = .endOfStream; return nil }
                status.pointee = .haveData
                sent = true
                return buffer
            }
            if let error { throw error }
            guard status != .error, resampled.frameLength > 0 else { throw Issue.format }
            output = resampled
        }
        guard let mono = output.floatChannelData?[0] else { throw Issue.format }
        return Array(UnsafeBufferPointer(start: mono, count: Int(output.frameLength)))
    }

    /// The timer includes reference encoding, generation and vocoding. It excludes
    /// downloads, model loading/compilation, disk I/O, decoding, and the audio sink.
    func render(reference: [Float], text: String, seed: UInt64, cancelled: () -> Bool) throws -> Result {
        guard !cancelled() else { throw Issue.cancelled }
        guard (1...72).contains(text.count), !text.contains("<"), !text.contains(">"),
              text.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) else { throw Issue.invalid }
        let started = DispatchTime.now().uptimeNanoseconds
        VoiceCompute.mark("Encode speaker")
        let voice = try speaker.voice(mono24k: reference)
        VoiceCompute.mark("Speaker vector ready")
        guard !cancelled() else { throw Issue.cancelled }
        let duration = Double(reference.count) / 24000
        let cap = Int(ceil(max(duration * 1.38, Double(text.count) / 3.4) * 12.5 + 14))
        let result = try engine.render(text: text, voice: voice, seed: seed, maxFrames: min(245, max(60, cap)),
                                       language: "zh", cancelled: cancelled)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) * 0.000001
        VoiceCompute.mark("Voice stop " + result.stopReason.rawValue + " duration " + String(result.audioSeconds))
        guard result.stopReason != .cancelled, !cancelled() else { throw Issue.cancelled }
        guard result.stopReason == .eos || result.stopReason == .trailingSilence,
              result.sampleRate == 24_000, result.frames < result.frameCap,
              result.silenceBefore.longestPause < 2, result.silence.speechLevelDB > -47,
              result.samples.allSatisfy({ $0.isFinite }), result.audioSeconds > 0.75,
              (0.45...1.65).contains(result.audioSeconds / duration) else { throw Issue.rejected }
        let sourceDB = QwenSilence.analyze(samples: reference, sampleRate: 24_000).speechLevelDB
        let delta = min(4.0, max(-4.0, sourceDB - result.silence.speechLevelDB))
        let wave = try Self.wave(result.samples, gain: Float(pow(10.0, delta / 20.0)))
        return Result(wave: wave, milliseconds: elapsed, seconds: result.audioSeconds)
    }

    static func wave(_ mono: [Float], gain: Float = 1) throws -> Data {
        let peak = mono.reduce(Float.zero) { max($0, abs($1)) }
        guard mono.count <= 600000, peak.isFinite, peak > 0.001, gain > 0, gain.isFinite,
              mono.allSatisfy({ $0.isFinite }) else { throw Issue.invalid }
        let level = min(gain, 0.94 / peak)
        let count = UInt32(mono.count * 2)
        var out = Data(capacity: Int(count) + 44)
        func append<T: FixedWidthInteger>(_ value: T) {
            var bytes = value.littleEndian
            withUnsafeBytes(of: &bytes) { out.append(contentsOf: $0) }
        }
        out.append(contentsOf: "RIFF".utf8)
        append(count + 36)
        out.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(24000)); append(UInt32(48000)); append(UInt16(2)); append(UInt16(16))
        out.append(contentsOf: "data".utf8)
        append(count)
        let pcm = mono.map { Int16(($0 * level * 32767).rounded()).littleEndian }
        pcm.withUnsafeBytes { out.append(contentsOf: $0) }
        return out
    }
}
#endif
