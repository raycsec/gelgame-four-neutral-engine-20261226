// Adapted from https://github.com/TinyTrashLabs/gloam-voice-studio
// Sources/QwenANE/QwenVoiceFiles.swift @ 52fde7611153e251c08986c1a4326c7b7c794ac0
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

/// A prepared voice matched to a single local line.
public struct QwenVoiceFiles: Sendable {
    /// Transcript of the reference clip.
    public var refText: String
    /// Speech-tokenizer codes of the reference clip: 16 codebooks x T frames.
    public var refCodes: [[Int]]
    /// x-vector speaker embedding (1024 floats).
    public var spkEmbedding: [Float]

    public init(refText: String, refCodes: [[Int]], spkEmbedding: [Float]) {
        self.refText = refText; self.refCodes = refCodes; self.spkEmbedding = spkEmbedding
    }


    private(set) var isSpeakerOnly = false

    /// Use this explicit mode only for an embedding extracted by the local encoder.
    init(speakerOnly embedding: [Float]) throws {
        guard embedding.count == 1024, embedding.allSatisfy({ $0.isFinite }),
              embedding.contains(where: { abs($0) > 0.00001 }) else {
            throw QwenANEError.invalid("unusable speaker vector")
        }
        self.init(refText: "", refCodes: Array(repeating: [], count: 16), spkEmbedding: embedding)
        isSpeakerOnly = true
    }

    func validatePrompt(dimension: Int) throws {
        guard spkEmbedding.count == dimension, spkEmbedding.allSatisfy({ $0.isFinite }) else {
            throw QwenANEError.invalid("wrong speaker dimension or non-finite embedding")
        }
        if isSpeakerOnly {
            guard refText.isEmpty, refCodes.count == 16, refCodes.allSatisfy({ $0.isEmpty }) else {
                throw QwenANEError.invalid("inconsistent speaker-only prompt")
            }
        } else {
            try Self.validate(refCodes: refCodes)
        }
    }

    /// Codebook size of every one of the 16 groups (talker codes and code-predictor sub-codes alike).
    public static let codebookSize = 2048

    /// Throws unless `refCodes` is 16 equal-length, non-empty rows of codes in `0..<codebookSize`.
    /// Out-of-range codes would index the memory-mapped embedding tables past their end.
    public static func validate(refCodes: [[Int]]) throws {
        guard refCodes.count == 16, let t = refCodes.first?.count, t > 0, refCodes.allSatisfy({ $0.count == t }) else {
            throw QwenANEError.invalid("refCodes must be 16 rows of equal, non-zero length")
        }
        for (g, row) in refCodes.enumerated() {
            if let bad = row.first(where: { $0 < 0 || $0 >= codebookSize }) {
                throw QwenANEError.invalid("refCodes[\(g)] has code \(bad) outside 0..<\(codebookSize)")
            }
        }
    }

    /// T x 16, frame-major (the vocoder's context).
    var referenceFrames: [Int64] {
        let T = refCodes[0].count
        var out = [Int64](repeating: 0, count: T * 16)
        for g in 0..<16 { for t in 0..<T { out[t * 16 + g] = Int64(refCodes[g][t]) } }
        return out
    }
}
#endif
