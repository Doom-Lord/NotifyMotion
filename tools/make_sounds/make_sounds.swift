// SPDX-License-Identifier: GPL-3.0-or-later
// Generates NotifyMotion's built-in alert tones (PRD §5.1) as 48 kHz mono 16-bit CAF files.
// Pure math, no randomness: the same script always gives the same samples. Output is own work, CC0.
// Spoken alerts are NOT made here: Apple's system-voice licence forbids redistributing their output,
// so the app renders them on the user's Mac at first use (see PROGRESS.md Decisions).
// Usage: swift tools/make_sounds/make_sounds.swift Resources/Sounds
import AVFoundation
import Foundation

let rate = 48_000.0

struct Partial { var freq: Double; var amp: Double; var decay: Double }

func silence(_ seconds: Double) -> [Double] { [Double](repeating: 0, count: Int(seconds * rate)) }

/// Sum of decaying sines with a 5 ms attack (no click).
func tone(_ partials: [Partial], seconds: Double) -> [Double] {
    let n = Int(seconds * rate)
    var out = [Double](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / rate
        let attack = min(1, t / 0.005)
        var v = 0.0
        for p in partials { v += p.amp * exp(-t / p.decay) * sin(2 * .pi * p.freq * t) }
        out[i] = v * attack
    }
    return out
}

/// Constant beep with 5 ms fades, slightly rounded square (fundamental + 3rd harmonic).
func beep(_ freq: Double, _ seconds: Double) -> [Double] {
    let n = Int(seconds * rate)
    return (0..<n).map { i in
        let t = Double(i) / rate
        let env = min(1, t / 0.005, (seconds - t) / 0.005)
        return env * (sin(2 * .pi * freq * t) + 0.25 * sin(6 * .pi * freq * t))
    }
}

func mix(_ a: [Double], _ b: [Double], offset: Double) -> [Double] {
    let o = Int(offset * rate)
    var out = a + [Double](repeating: 0, count: max(0, o + b.count - a.count))
    for (i, v) in b.enumerated() { out[o + i] += v }
    return out
}

func fadeOut(_ x: [Double], _ seconds: Double) -> [Double] {
    let n = Int(seconds * rate)
    var x = x
    for k in 0..<min(n, x.count) { x[x.count - 1 - k] *= Double(k) / Double(n) }
    return x
}

func bell(_ f: Double, _ decay: Double) -> [Partial] {
    [Partial(freq: f, amp: 1, decay: decay), Partial(freq: f * 2.0, amp: 0.5, decay: decay * 0.6),
     Partial(freq: f * 2.76, amp: 0.35, decay: decay * 0.45), Partial(freq: f * 5.4, amp: 0.15, decay: decay * 0.25),
     Partial(freq: f * 8.93, amp: 0.08, decay: decay * 0.15)]
}

var sounds: [(String, [Double])] = []

sounds.append(("soft-chime", fadeOut(mix(tone([Partial(freq: 1046.5, amp: 1, decay: 0.45), Partial(freq: 2093, amp: 0.2, decay: 0.2)], seconds: 1.6),
                                          tone([Partial(freq: 1318.5, amp: 0.8, decay: 0.5), Partial(freq: 2637, amp: 0.15, decay: 0.2)], seconds: 1.3), offset: 0.18), 0.1)))
sounds.append(("doorbell", fadeOut(mix(tone(bell(659.25, 0.6), seconds: 2.2), tone(bell(523.25, 0.7), seconds: 1.6), offset: 0.55), 0.15)))
var triple: [Double] = []
for _ in 0..<3 { triple += beep(1000, 0.12) + silence(0.1) }
sounds.append(("triple-beep", triple))
var urgent: [Double] = []
for k in 0..<8 { urgent += beep(k % 2 == 0 ? 1400 : 1800, 0.08) + silence(0.04) }
sounds.append(("urgent-beep", urgent))
do {
    let seconds = 2.4, n = Int(seconds * rate)
    var phase = 0.0
    var out = [Double](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / rate
        let f = 1000 - 400 * cos(2 * .pi * t / 1.2) // 600 → 1400 → 600 Hz, twice
        phase += 2 * .pi * f / rate
        out[i] = min(1, t / 0.01, (seconds - t) / 0.05) * sin(phase)
    }
    sounds.append(("siren-sweep", out))
}
sounds.append(("bell-ding", fadeOut(tone(bell(880, 0.8), seconds: 2.5), 0.2)))
sounds.append(("gentle-ping", fadeOut(tone([Partial(freq: 1760, amp: 1, decay: 0.18), Partial(freq: 3520, amp: 0.1, decay: 0.08)], seconds: 0.9), 0.1)))

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/Sounds")
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let fileSettings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                   AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true)!
for (name, samples) in sounds {
    let peak = samples.map(abs).max() ?? 1
    let gain = 0.708 / peak // −3 dBFS
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = AVAudioFrameCount(samples.count)
    let p = buffer.int16ChannelData![0]
    for (i, v) in samples.enumerated() { p[i] = Int16((v * gain * 32767).rounded()) }
    let url = outDir.appending(path: "\(name).caf")
    try? FileManager.default.removeItem(at: url)
    let file = try AVAudioFile(forWriting: url, settings: fileSettings, commonFormat: .pcmFormatInt16, interleaved: true)
    try file.write(from: buffer)
    print(String(format: "%@.caf  %.2f s", name, Double(samples.count) / rate))
}
