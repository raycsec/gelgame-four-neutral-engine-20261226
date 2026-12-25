// Adapted from https://github.com/TinyTrashLabs/gloam-voice-studio
// Sources/QwenANE/QwenVoicePrep.swift @ 52fde7611153e251c08986c1a4326c7b7c794ac0
// Changes for offline dialogue use: speaker-vector prompts, bounded inputs,
// cold vocoder start, no on-device voice import, and platform guards.
// MIT License
// 
// Copyright (c) 2026 TinyTrashLabs
// 
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
// 
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
// 
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

#if canImport(CoreML) && canImport(Accelerate)
import Foundation
import CoreML

enum VoiceCompute {
    @inline(__always) static func mark(_ operation: @autoclosure () -> String) {
        #if VOICE_DIAGNOSTICS
        let line = String(format:"%.3f", ProcessInfo.processInfo.systemUptime) + " " + operation() + "\n"
        FileHandle.standardError.write(Data(line.utf8))
        #endif
    }
    static var units: MLComputeUnits {
        #if VOICE_CPU_TEST
        return .cpuOnly
        #else
        return .cpuAndNeuralEngine
        #endif
    }
}

/// Only retained by the serial speech worker.
@available(iOS 18.0, macOS 15.0, *)
final class MandarinSpeaker {
    static let speakerFrames = 4096
    private let model: MLModel

    init(base: URL) throws {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuOnly
        let url = base.appendingPathComponent("coreml/QwenSpeakerEncoder.mlmodelc")
        VoiceCompute.mark("Load speaker")
        model = try MLModel(contentsOf: url, configuration: cfg)
    }

    func voice(mono24k x: [Float]) throws -> QwenVoiceFiles {
        guard (12000...360000).contains(x.count),
              x.allSatisfy({ $0.isFinite && abs($0) <= 1.5 }),
              x.contains(where: { abs($0) > 0.01 }) else {
            throw QwenANEError.invalid("invalid reference")
        }
        return try QwenVoiceFiles(speakerOnly: Self.embedding(model, x, dimension: 1024))
    }

    /// Length of a fixed-shape model input along `axis` (the encoders are built for one padded size).
    static func inputLength(_ model: MLModel, _ name: String, axis: Int, default d: Int) -> Int {
        let shape = model.modelDescription.inputDescriptionsByName[name]?.multiArrayConstraint?.shape ?? []
        return axis < shape.count ? shape[axis].intValue : d
    }

    private static func embedding(_ model: MLModel, _ x: [Float], dimension: Int) throws -> [Float] {
        let (mel, frames) = QwenMel.logMel(x)
        let F = inputLength(model, "mel", axis: 1, default: speakerFrames)
        guard frames > 0, frames <= F, F <= 4096, mel.count == frames * QwenMel.nMels else { throw QwenANEError.invalid("reference exceeds model capacity") }
        let arr = try MLMultiArray(shape: [1, NSNumber(value: F), NSNumber(value: QwenMel.nMels)], dataType: .float32)
        let p = arr.dataPointer.bindMemory(to: Float.self, capacity: F * QwenMel.nMels)
        p.initialize(repeating: 0, count: F * QwenMel.nMels)
        mel.withUnsafeBufferPointer { p.update(from: $0.baseAddress!, count: mel.count) }
        let n = try MLMultiArray(shape: [1], dataType: .int32)
        n[0] = NSNumber(value: frames)
        let out: MLFeatureProvider
        do {
            out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["mel": arr, "n_frames": n]))
        } catch { throw QwenANEError.invalid("speaker encoder: \(error)") }
        guard let e = out.featureValue(for: "embedding")?.multiArrayValue, e.count == dimension else {
            throw QwenANEError.invalid("speaker encoder returned no \(dimension)-value embedding (is this model set the other size's?)")
        }
        return (0..<dimension).map { e[$0].floatValue }
    }

}
#endif
