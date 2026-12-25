// Adapted from https://github.com/TinyTrashLabs/gloam-voice-studio
// Sources/QwenANE/QwenBreak.swift @ 52fde7611153e251c08986c1a4326c7b7c794ac0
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

public enum QwenReadRules {
    // MARK: Runaway frame cap

    /// The fixed cap rate: a take may run 6 frames (80 ms each) per token of its text. A 160-character part
    /// (~44 tokens) stops at 264 frames (21.1 s), which cuts a slow or pause-heavy voice off mid-sentence.
    public static let baseFramesPerToken = 6
    /// The cap never drops under this many frames (6 s), whatever the text length.
    public static let minFrameCap = 75
    /// The cap never exceeds this many frames.
    public static let maxFrameCap = 4096
    /// The voice-following cap allows this many times the voice's own pace.
    public static let voicePaceMargin = 2.0
    /// A measured voice pace (frames per token) is clamped to this range, so a broken reference (a
    /// transcript of one word, or of a different clip) cannot give an absurd cap.
    public static let voiceFramesPerTokenRange: ClosedRange<Double> = 3...20
    /// The highest frames-per-token rate `frameCap` can give (`voicePaceMargin` x the range's top, 40).
    /// A backend whose own length clamp multiplies the text's tokens by a fixed factor (the MLX fork's
    /// `framesPerTextToken`) sets that factor to this, so the cap passed in is the one that binds.
    public static let maxFramesPerToken = Int((voicePaceMargin * voiceFramesPerTokenRange.upperBound).rounded(.up))

    /// The voice's pace from its own reference: codec frames per transcript token (the same tokenizer that
    /// counts a line's text tokens), clamped to `voiceFramesPerTokenRange`. Nil when either count is not
    /// positive (no reference to measure).
    public static func voiceFramesPerToken(referenceFrames: Int, referenceTokens: Int) -> Double? {
        guard referenceFrames > 0, referenceTokens > 0 else { return nil }
        let r = Double(referenceFrames) / Double(referenceTokens)
        return min(voiceFramesPerTokenRange.upperBound, max(voiceFramesPerTokenRange.lowerBound, r))
    }

    /// Frames a take of a line with `textTokens` tokens may generate before the runaway cap stops it:
    /// the larger of `baseFramesPerToken` x tokens and `voicePaceMargin` x the voice's pace x tokens
    /// (rounded up), at least `minFrameCap`, at most `maxFrameCap`, and never past `window` (the frames
    /// that fit the KV window after the prompt). A nil pace is the fixed 6-per-token cap. Every Qwen
    /// backend (the Neural Engine, the iPhone's MLX path) stops a take here; EOS, the trailing-silence
    /// stop and the derail rules are unchanged.
    public static func frameCap(textTokens: Int, voiceFramesPerToken: Double?, window: Int = .max) -> Int {
        let n = max(0, textTokens)
        var cap = baseFramesPerToken * n
        if let r = voiceFramesPerToken, r.isFinite {
            let clamped = min(voiceFramesPerTokenRange.upperBound, max(voiceFramesPerTokenRange.lowerBound, r))
            cap = max(cap, Int((voicePaceMargin * clamped * Double(n)).rounded(.up)))
        }
        return max(0, min(window, min(maxFrameCap, max(minFrameCap, cap))))
    }

}
#endif
