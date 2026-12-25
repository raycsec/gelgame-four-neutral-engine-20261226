// Adapted from https://github.com/TinyTrashLabs/gloam-voice-studio
// Sources/QwenANE/Audio.swift @ 52fde7611153e251c08986c1a4326c7b7c794ac0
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

let sampleRate = 24000
let samplesPerFrame = 1920

/// Frames to keep: cuts only TRUE trailing silence -- the run after the last audible chunk, when it
/// is at least `stopS` long (keeping `stopS` of it, as the streaming tracker would have). A long
/// pause with speech after it is never a cut point: that used to drop whole sentences mid-part
/// (Spanish takes pause >1.5 s mid-line); mid-line pauses are shortened by `QwenSilence.cap`.
func trailingSilenceCut(_ wav: [Float], frames total: Int, chunk: Int = 12, floorDb: Float = -35, stopS: Float = 1.5) -> Int {
    let win = sampleRate / 50
    var lastLoudSample = -1
    var done = 0
    while done + chunk <= total {
        let a = done * samplesPerFrame, b = (done + chunk) * samplesPerFrame
        for w in 0..<((b - a) / win) {
            var ss: Float = 0
            for i in 0..<win { let v = wav[a + w * win + i]; ss += v * v }
            if 20 * log10f(sqrtf(ss / Float(win)) + 1e-9) > floorDb { lastLoudSample = a + (w + 1) * win }
        }
        done += chunk
    }
    guard lastLoudSample >= 0 else { return total }
    let trailing = Float(total * samplesPerFrame - lastLoudSample) / Float(sampleRate)
    guard trailing >= stopS else { return total }
    let keep = lastLoudSample + Int(stopS * Float(sampleRate))
    return min(total, (keep + samplesPerFrame - 1) / samplesPerFrame)
}
#endif
