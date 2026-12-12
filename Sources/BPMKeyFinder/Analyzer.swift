import Accelerate
import AVFoundation
import Foundation

// Tempo and key detection. Everything runs on the device with Accelerate; no network.
//
// Tempo: spectral-flux onset envelope → autocorrelation → metrical-level choice → a fine
// pulse-train search (0.01 BPM steps) over the whole track for an exact value.
// Key: tuning-corrected, whitened chroma from an 11 kHz spectrogram, matched to key profiles.

struct Analysis: Codable, Equatable {
    var bpm: Double              // 0 when no steady beat was found
    var bpmConfidence: Double    // 0…1
    var tonic: Int               // pitch class, 0 = C; -1 when no key was found
    var minor: Bool
    var keyConfidence: Double    // 0…1
    var duration: Double         // seconds
    var tuningCents: Double      // deviation from A = 440 Hz
    var altTonic: Int = -1       // runner-up key, shown when the key is uncertain
    var altMinor: Bool = false

    var hasTempo: Bool { bpm > 0 }
    var hasKey: Bool { tonic >= 0 }
}

enum AnalysisError: LocalizedError {
    case unreadable(String), tooShort, silent

    var errorDescription: String? {
        switch self {
        case .unreadable(let why): return "Couldn't read this file (\(why))."
        case .tooShort: return "This file is too short to analyze."
        case .silent: return "This file is silent."
        }
    }
}

enum Analyzer {
    static let rate = 22050.0
    static let maxSeconds = 15.0 * 60   // longer files: the first 15 minutes

    static func analyze(_ url: URL) throws -> Analysis {
        let (samples, duration) = try loadMono(url, rate: rate)
        guard samples.count > Int(rate * 0.5) else { throw AnalysisError.tooShort }
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count))
        guard peak > 1e-4 else { throw AnalysisError.silent }

        let tempo = Tempo.estimate(samples, rate: rate, duration: duration)
        let key = Key.estimate(samples, rate: rate)
        return Analysis(bpm: tempo.bpm, bpmConfidence: tempo.confidence,
                        tonic: key.tonic, minor: key.minor, keyConfidence: key.confidence,
                        duration: duration, tuningCents: key.tuningCents,
                        altTonic: key.altTonic, altMinor: key.altMinor)
    }

    // MARK: Decoding

    /// Any format Core Audio reads (WAV, AIFF, MP3, M4A/AAC, ALAC, FLAC, CAF), as mono at `rate`.
    static func loadMono(_ url: URL, rate: Double) throws -> (samples: [Float], seconds: Double) {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch {
            throw AnalysisError.unreadable("not an audio format macOS can open")
        }
        let inFmt = file.processingFormat
        let channels = Int(inFmt.channelCount)
        guard channels > 0, inFmt.sampleRate > 0,
              let monoIn = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inFmt.sampleRate,
                                         channels: 1, interleaved: false),
              let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                         channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: monoIn, to: outFmt)
        else { throw AnalysisError.unreadable("unsupported audio layout") }
        conv.sampleRateConverterQuality = AVAudioQuality.high.rawValue

        let chunk: AVAudioFrameCount = 32768
        let outCap = AVAudioFrameCount(Double(chunk) * rate / inFmt.sampleRate) + 2048
        guard let readBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: chunk),
              let monoBuf = AVAudioPCMBuffer(pcmFormat: monoIn, frameCapacity: chunk),
              let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: outCap)
        else { throw AnalysisError.unreadable("out of memory") }

        let limit = AVAudioFramePosition(maxSeconds * inFmt.sampleRate)
        var out: [Float] = []
        out.reserveCapacity(Int(Double(min(file.length, limit)) * rate / inFmt.sampleRate) + 4096)
        var done = false
        while true {
            var err: NSError?
            let status = conv.convert(to: outBuf, error: &err) { _, st in
                if done || file.framePosition >= min(file.length, limit) {
                    done = true; st.pointee = .endOfStream; return nil
                }
                do { try file.read(into: readBuf, frameCount: chunk) } catch {
                    done = true; st.pointee = .endOfStream; return nil
                }
                let n = Int(readBuf.frameLength)
                if n == 0 { done = true; st.pointee = .endOfStream; return nil }
                let src = readBuf.floatChannelData!, dst = monoBuf.floatChannelData![0]
                dst.update(from: src[0], count: n)
                if channels > 1 {
                    for c in 1..<channels { vDSP_vadd(dst, 1, src[c], 1, dst, 1, vDSP_Length(n)) }
                    var s = 1 / Float(channels)
                    vDSP_vsmul(dst, 1, &s, dst, 1, vDSP_Length(n))
                }
                monoBuf.frameLength = AVAudioFrameCount(n)
                st.pointee = .haveData
                return monoBuf
            }
            if status == .error { throw AnalysisError.unreadable(err?.localizedDescription ?? "decoding failed") }
            let n = Int(outBuf.frameLength)
            if n > 0 { out.append(contentsOf: UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: n)) }
            if status == .endOfStream || (done && n == 0) { break }
        }
        return (out, Double(min(file.length, limit)) / inFmt.sampleRate)
    }
}

// MARK: - FFT

/// Power spectrum of Hann-windowed frames of a fixed size.
final class Spectrum {
    let n: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let window: [Float]
    private var buf: [Float], re: [Float], im: [Float]

    init(size n: Int) {
        self.n = n
        log2n = vDSP_Length(log2(Double(n)))
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        buf = [Float](repeating: 0, count: n)
        re = [Float](repeating: 0, count: n / 2)
        im = [Float](repeating: 0, count: n / 2)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Writes n/2 power values (bin k ↔ k·rate/n Hz) for the frame starting at `start`.
    func power(_ x: UnsafePointer<Float>, into out: UnsafeMutablePointer<Float>) {
        vDSP_vmul(x, 1, window, 1, &buf, 1, vDSP_Length(n))
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                buf.withUnsafeBufferPointer { b in
                    b.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                let nyq = i[0]
                i[0] = 0
                vDSP_zvmags(&split, 1, out, 1, vDSP_Length(n / 2))
                _ = nyq
            }
        }
        var scale = 1 / Float(n * n)
        vDSP_vsmul(out, 1, &scale, out, 1, vDSP_Length(n / 2))
    }
}

// MARK: - Tempo

enum Tempo {
    struct Result { var bpm: Double; var confidence: Double }

    static let fftSize = 1024, hop = 256

    static func estimate(_ x: [Float], rate: Double, duration: Double) -> Result {
        let fps = rate / Double(hop)
        let nov = novelty(x, rate: rate)
        guard nov.count > Int(fps * 3) else { return Result(bpm: 0, confidence: 0) }

        // Autocorrelation of the onset envelope, lags up to 4 beats at 50 BPM.
        let maxLag = min(nov.count - 1, Int(fps * 60 / 50 * 4) + 2)
        let acf = autocorrelation(nov, maxLag: maxLag)

        // Salience of each tempo: the beat period and its multiples (bars) should all line up.
        func a(_ lag: Double) -> Double {
            guard lag >= 1, lag < Double(acf.count - 1) else { return 0 }
            let i = Int(lag), f = lag - Double(i)
            return Double(acf[i]) * (1 - f) + Double(acf[i + 1]) * f
        }
        func salience(_ bpm: Double) -> Double {
            let p = 60 * fps / bpm
            return a(p) + 0.5 * a(2 * p) + 0.33 * a(3 * p) + 0.25 * a(4 * p)
        }

        // Strongest periodicity in a wide range, with a mild preference for common tempos.
        var best = 0.0, bestScore = -Double.infinity
        var scores: [(Double, Double)] = []
        var b = 50.0
        while b <= 220 {
            let s = salience(b)
            scores.append((b, s))
            let prior = exp(-0.5 * pow(log2(b / Params.center) / Params.width, 2))
            if s * prior > bestScore { bestScore = s * prior; best = b }
            b += 0.25
        }
        guard best > 0 else { return Result(bpm: 0, confidence: 0) }

        // Pick the metrical level a producer would call the tempo.
        best = chooseLevel(best, salience: salience)

        // Exact value: align a pulse train with the onsets across the whole track.
        var fine = refine(nov, fps: fps, around: best)

        // Loops are cut to a whole number of bars. If the length gives a tempo the onsets
        // don't contradict, it is exact — and it settles pads and vocals that have few onsets.
        if let loop = loopTempo(duration: duration, onsets: fine, salience: salience) {
            fine = loop
        }

        // Confidence: how far the winning periodicity stands out from the typical one.
        let top = salience(fine)
        let mean = scores.map(\.1).reduce(0, +) / Double(scores.count)
        // Calibrated on labelled loops and tracks: below 0.2 about half are right, above 0.5 about 90 %.
        let conf = max(0, min(1, (top - mean - 0.1) / 0.7))
        return Result(bpm: fine, confidence: conf)
    }

    /// The tempo at which `duration` is 1, 2, 4, 8… bars of 4/4 (or ½, ¼ bar), in 70–180 BPM,
    /// when the onsets agree with it or at least don't clearly favour another tempo.
    static func loopTempo(duration: Double, onsets: Double, salience: (Double) -> Double) -> Double? {
        guard duration >= 1.2, duration <= Params.loopMax else { return nil }
        var c = 240 / duration
        while c < Params.low { c *= 2 }
        while c >= Params.high { c /= 2 }
        // Same pulse as the onsets, at the other octave: keep the onsets' octave.
        for f in [2.0, 0.5] where abs(onsets / (c * f) - 1) < 0.015 && c * f >= 60 && c * f <= 200 { c *= f }
        if abs(onsets / c - 1) < 0.015 {
            // Both agree. The onsets are exact for rhythmic material; the length can include a tail.
            if abs(onsets - onsets.rounded()) <= 0.2 { return onsets.rounded() }
            return abs(c - c.rounded()) <= 0.15 ? c.rounded() : onsets
        }
        // Producers pick whole BPM values, and loops may carry a few milliseconds of tail:
        // a length that lands within 0.15 BPM of a whole value is very likely a loop at that value.
        let whole = c.rounded()
        let isWhole = abs(c - whole) <= 0.15
        if isWhole { c = whole }
        if isWhole { return c }
        return salience(c) >= salience(onsets) ? c : nil
    }

    /// Prefer a tempo in 70–180 BPM; between half and double, keep the faster one only when
    /// its own beat is clearly present (not just the off-beats of the slower one).
    static func chooseLevel(_ bpm: Double, salience: (Double) -> Double) -> Double {
        var b = bpm
        while b < Params.low { b *= 2 }
        while b >= Params.high { b /= 2 }
        // b in [low, high). Consider the other octave if it is also in range.
        let alt = b * 2 < Params.high ? b * 2 : (b / 2 >= Params.low ? b / 2 : 0)
        if alt > 0 {
            let sb = salience(b), sa = salience(alt)
            let fast = max(b, alt), slow = min(b, alt)
            let sFast = fast == b ? sb : sa, sSlow = slow == b ? sb : sa
            b = sFast >= sSlow * Params.fastBias ? fast : slow
        }
        return b
    }

    /// Searches ±2 % around `bpm` in 0.01 BPM steps for the pulse train that best fits the onsets.
    static func refine(_ nov: [Float], fps: Double, around bpm: Double) -> Double {
        let n = nov.count
        var bestB = bpm, bestS = -Double.infinity
        var b = bpm * 0.98
        nov.withUnsafeBufferPointer { v in
            while b <= bpm * 1.02 {
                let p = 60 * fps / b
                var bestPhase = -Double.infinity
                var phase = 0.0
                while phase < p {
                    var t = phase, sum = 0.0, count = 0
                    while t < Double(n - 1) {
                        let i = Int(t), f = Float(t - Double(i))
                        sum += Double(v[i] * (1 - f) + v[i + 1] * f)
                        count += 1
                        t += p
                    }
                    if count > 0 { bestPhase = max(bestPhase, sum / Double(count)) }
                    phase += 0.5
                }
                if bestPhase > bestS { bestS = bestPhase; bestB = b }
                b += 0.01
            }
        }
        return bestB
    }

    /// Spectral flux on log-compressed magnitudes, with the local mean removed.
    static func novelty(_ x: [Float], rate: Double) -> [Float] {
        let n = fftSize
        guard x.count > n else { return [] }
        let frames = (x.count - n) / hop + 1
        let bins = min(n / 2, Int(8000 / (rate / Double(n))))
        let spec = Spectrum(size: n)
        var power = [Float](repeating: 0, count: n / 2)
        var prev = [Float](repeating: 0, count: bins), cur = prev, diff = prev
        var flux = [Float](repeating: 0, count: frames)
        x.withUnsafeBufferPointer { xp in
            for f in 0..<frames {
                spec.power(xp.baseAddress! + f * hop, into: &power)
                // log(1 + γ·|X|)
                var count = Int32(bins)
                vvsqrtf(&cur, power, &count)
                var g: Float = 1000, one: Float = 1
                vDSP_vsmsa(cur, 1, &g, &one, &cur, 1, vDSP_Length(bins))
                vvlogf(&cur, cur, &count)
                if f > 0 {
                    vDSP_vsub(prev, 1, cur, 1, &diff, 1, vDSP_Length(bins))
                    var zero: Float = 0
                    vDSP_vthres(diff, 1, &zero, &diff, 1, vDSP_Length(bins))
                    var s: Float = 0
                    vDSP_sve(diff, 1, &s, vDSP_Length(bins))
                    flux[f] = s
                }
                swap(&prev, &cur)
            }
        }
        // Subtract a moving average (~0.4 s) and keep the positive part.
        let w = 35
        var out = [Float](repeating: 0, count: frames)
        var acc: Float = 0
        var prefix = [Float](repeating: 0, count: frames + 1)
        for i in 0..<frames { acc += flux[i]; prefix[i + 1] = acc }
        for i in 0..<frames {
            let lo = max(0, i - w / 2), hi = min(frames, i + w / 2 + 1)
            let mean = (prefix[hi] - prefix[lo]) / Float(hi - lo)
            out[i] = max(0, flux[i] - mean)
        }
        var mx: Float = 0
        vDSP_maxv(out, 1, &mx, vDSP_Length(frames))
        if mx > 0 { var s = 1 / mx; vDSP_vsmul(out, 1, &s, &out, 1, vDSP_Length(frames)) }
        return out
    }

    /// Normalized, unbiased autocorrelation of the mean-removed signal.
    static func autocorrelation(_ x: [Float], maxLag: Int) -> [Float] {
        var mean: Float = 0
        vDSP_meanv(x, 1, &mean, vDSP_Length(x.count))
        var neg = -mean
        var y = [Float](repeating: 0, count: x.count)
        vDSP_vsadd(x, 1, &neg, &y, 1, vDSP_Length(x.count))
        var out = [Float](repeating: 0, count: maxLag + 1)
        y.withUnsafeBufferPointer { p in
            for lag in 0...maxLag {
                var s: Float = 0
                let len = x.count - lag
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &s, vDSP_Length(len))
                out[lag] = s / Float(len)
            }
        }
        let zero = out[0]
        if zero > 0 { for i in out.indices { out[i] /= zero } }
        return out
    }
}

// MARK: - Key

enum Key {
    struct Result {
        var tonic: Int, minor: Bool, confidence: Double, tuningCents: Double
        var altTonic = -1, altMinor = false   // the runner-up key
    }

    static let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
    static let minorNames = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "B♭", "B"]

    static func name(tonic: Int, minor: Bool) -> String {
        guard tonic >= 0 else { return "—" }
        return (minor ? minorNames[tonic] : names[tonic]) + (minor ? " minor" : " major")
    }

    static func shortName(tonic: Int, minor: Bool) -> String {
        guard tonic >= 0 else { return "—" }
        return (minor ? minorNames[tonic] : names[tonic]) + (minor ? "m" : "")
    }

    /// Camelot wheel: C major = 8B, A minor = 8A, one step per fifth.
    static func camelot(tonic: Int, minor: Bool) -> String {
        guard tonic >= 0 else { return "—" }
        let major = minor ? (tonic + 3) % 12 : tonic
        let n = (major * 7 + 7) % 12 + 1
        return "\(n)\(minor ? "A" : "B")"
    }

    /// Open Key: C major = 1d, A minor = 1m.
    static func openKey(tonic: Int, minor: Bool) -> String {
        guard tonic >= 0 else { return "—" }
        let major = minor ? (tonic + 3) % 12 : tonic
        let n = (major * 7) % 12 + 1
        return "\(n)\(minor ? "m" : "d")"
    }

    static let fftSize = 8192, hop = 2048

    static func estimate(_ x22: [Float], rate: Double) -> Result {
        guard let (chroma, tuning) = chroma(x22, rate: rate) else {
            return Result(tonic: -1, minor: false, confidence: 0, tuningCents: 0)
        }
        return classify(chroma, tuningCents: tuning * 100)
    }

    /// Whole-track chroma (12 values, C first) and the tuning offset in semitones.
    static func chroma(_ x22: [Float], rate: Double) -> ([Double], Double)? {
        let none: ([Double], Double)? = nil
        let x = decimate2(x22)
        let sr = rate / 2
        let n = fftSize
        guard x.count > n else { return none }
        let frames = (x.count - n) / hop + 1
        let half = n / 2
        let binHz = sr / Double(n)
        let spec = Spectrum(size: n)

        // MIDI 28 (E1, 41 Hz) … 84 (C6, 1047 Hz): fundamentals and the first harmonics.
        let lowMidi = 28, highMidi = 84
        let kLo = Int(midiHz(Double(lowMidi) - 0.5) / binHz), kHi = min(half - 2, Int(midiHz(Double(highMidi) + 0.5) / binHz) + 1)

        // Pass 1: spectrogram, and a tuning estimate from spectral peaks.
        var spectra = [Float](repeating: 0, count: frames * (kHi - kLo + 1))
        let width = kHi - kLo + 1
        var power = [Float](repeating: 0, count: half)
        var tunC = 0.0, tunS = 0.0, tunW = 0.0
        x.withUnsafeBufferPointer { xp in
            for f in 0..<frames {
                spec.power(xp.baseAddress! + f * hop, into: &power)
                var count = Int32(width)
                spectra.withUnsafeMutableBufferPointer { sp in
                    power.withUnsafeBufferPointer { pw in
                        vvsqrtf(sp.baseAddress! + f * width, pw.baseAddress! + kLo, &count)
                    }
                }
                // Peaks: local maxima, interpolated, weighted by magnitude.
                let base = f * width
                for k in 1..<(width - 1) {
                    let m = spectra[base + k]
                    guard m > spectra[base + k - 1], m >= spectra[base + k + 1], m > 1e-4 else { continue }
                    let a = log(Double(spectra[base + k - 1]) + 1e-12), b = log(Double(m) + 1e-12),
                        c = log(Double(spectra[base + k + 1]) + 1e-12)
                    let d = 0.5 * (a - c) / (a - 2 * b + c)
                    let hz = (Double(k + kLo) + (d.isFinite ? d : 0)) * binHz
                    guard hz > 80 else { continue }   // low bins are too coarse for tuning
                    let p = 12 * log2(hz / 440) + 69
                    let dev = p - p.rounded()
                    tunC += Double(m) * cos(2 * .pi * dev)
                    tunW += Double(m)
                    tunS += Double(m) * sin(2 * .pi * dev)
                }
            }
        }
        var tuning = atan2(tunS, tunC) / (2 * .pi)   // semitones, −0.5…0.5
        // Only trust it when the peaks agree (a clearly detuned recording). Busy mixes scatter
        // too much to tell, and then A = 440 Hz is the safe assumption.
        let agreement = tunW > 0 ? hypot(tunS, tunC) / tunW : 0
        if agreement < 0.2 { tuning = 0 }

        // Bin → semitone weights (raised cosine around each tuned semitone centre).
        let semis = highMidi - lowMidi + 1
        var map: [(bin: Int, semi: Int, w: Float)] = []
        for k in 0..<width {
            let hz = Double(k + kLo) * binHz
            guard hz > 0 else { continue }
            let p = 12 * log2(hz / 440) + 69 - tuning
            let m = Int(p.rounded())
            guard m >= lowMidi, m <= highMidi else { continue }
            let d = abs(p - Double(m))
            let w = cos(.pi * d)
            map.append((k, m - lowMidi, Float(w * w)))
        }

        // Pass 2: semitone spectrum per frame → whitened → chroma.
        var chroma = [Double](repeating: 0, count: 12)
        var semi = [Float](repeating: 0, count: semis)
        var frameEnergy = [Float](repeating: 0, count: frames)
        var frameChroma = [[Double]](repeating: [Double](repeating: 0, count: 12), count: frames)
        for f in 0..<frames {
            for i in 0..<semis { semi[i] = 0 }
            let base = f * width
            for e in map { semi[e.semi] += spectra[base + e.bin] * e.w }
            // Whitening: subtract the local spectral floor so drums and noise don't colour the chroma.
            var white = [Float](repeating: 0, count: semis)
            for i in 0..<semis {
                let lo = max(0, i - Params.whiten), hi = min(semis - 1, i + Params.whiten)
                var s: Float = 0
                for j in lo...hi { s += semi[j] }
                let floor = s / Float(hi - lo + 1)
                white[i] = max(0, semi[i] - floor * Params.whitenAmount)
            }
            var c = [Double](repeating: 0, count: 12)
            var e: Double = 0
            for i in 0..<semis {
                let midi = i + lowMidi
                let v = Double(white[i]) * (midi < 52 ? Params.bassWeight : 1)
                c[midi % 12] += v
                e += v
            }
            frameEnergy[f] = Float(e)
            frameChroma[f] = c
        }
        // Weight frames by loudness (compressed), skip near-silent ones.
        var maxE: Float = 0
        vDSP_maxv(frameEnergy, 1, &maxE, vDSP_Length(frames))
        guard maxE > 0 else { return none }
        for f in 0..<frames {
            let e = Double(frameEnergy[f])
            guard e > Double(maxE) * 0.01 else { continue }
            let w = pow(e, Params.frameExp) / e
            for p in 0..<12 { chroma[p] += frameChroma[f][p] * w }
        }
        guard chroma.reduce(0, +) > 0 else { return none }
        return (chroma, tuning)
    }

    static func classify(_ chroma: [Double], tuningCents: Double) -> Result {
        // Match against the 24 rotations of the major and minor profiles.
        var scores: [(tonic: Int, minor: Bool, r: Double)] = []
        let (majP, minP) = Params.profiles
        for t in 0..<12 {
            let rotated = (0..<12).map { chroma[($0 + t) % 12] }
            scores.append((t, false, pearson(rotated, majP)))
            scores.append((t, true, pearson(rotated, minP)))
        }
        scores.sort { $0.r > $1.r }
        let top = scores[0], second = scores[1]
        // How well the chroma fits the best key predicts accuracy far better than the margin over the next.
        let conf = max(0, min(1, (top.r - 0.55) / 0.35))
        return Result(tonic: top.tonic, minor: top.minor, confidence: conf, tuningCents: tuningCents,
                      altTonic: second.tonic, altMinor: second.minor)
    }

    static func midiHz(_ m: Double) -> Double { 440 * pow(2, (m - 69) / 12) }

    static func pearson(_ a: [Double], _ b: [Double]) -> Double {
        let ma = a.reduce(0, +) / 12, mb = b.reduce(0, +) / 12
        var num = 0.0, da = 0.0, db = 0.0
        for i in 0..<12 { num += (a[i] - ma) * (b[i] - mb); da += (a[i] - ma) * (a[i] - ma); db += (b[i] - mb) * (b[i] - mb) }
        return da > 0 && db > 0 ? num / sqrt(da * db) : 0
    }

    /// Low-pass (windowed sinc) and keep every other sample.
    static func decimate2(_ x: [Float]) -> [Float] {
        let taps = 63
        var h = [Float](repeating: 0, count: taps)
        let fc = 0.23   // of the input rate; keeps up to ~5 kHz at 22 kHz input
        for i in 0..<taps {
            let m = Double(i - taps / 2)
            let sinc = m == 0 ? 2 * fc : sin(2 * .pi * fc * m) / (.pi * m)
            let w = 0.42 - 0.5 * cos(2 * .pi * Double(i) / Double(taps - 1)) + 0.08 * cos(4 * .pi * Double(i) / Double(taps - 1))
            h[i] = Float(sinc * w)
        }
        let outCount = (x.count - taps) / 2 + 1
        guard outCount > 0 else { return [] }
        var out = [Float](repeating: 0, count: outCount)
        vDSP_desamp(x, 2, h, &out, vDSP_Length(outCount), vDSP_Length(taps))
        return out
    }
}

// MARK: - Settings

/// Chosen on ~800 labelled loops, beats and stems (sample packs and producer-named files).
enum Params {
    // Tempo
    static let center = 120.0, width = 1.0     // prior over tempo, in octaves
    static let low = 70.0, high = 180.0         // the range a tempo is reported in
    static let fastBias = 0.6                   // faster octave wins if its salience is ≥ 60 % of the slower one's
    static let loopMax = 70.0                   // seconds: longer files are not treated as loops
    // Key
    static let whiten = 6                       // semitones either side for the spectral floor
    static let whitenAmount: Float = 1.0
    static let bassWeight = 1.0
    static let frameExp = 0.5                   // frame weight ∝ energy^0.5
    /// Temperley's major profile; his minor profile with the ♭7 and leading tone swapped, since
    /// pop, hip-hop and dance music use the natural minor. (+4 % exact keys over the original.)
    static let profiles: ([Double], [Double]) = (
        [0.748, 0.060, 0.488, 0.082, 0.670, 0.460, 0.096, 0.715, 0.104, 0.366, 0.057, 0.400],
        [0.712, 0.084, 0.474, 0.618, 0.049, 0.460, 0.105, 0.747, 0.404, 0.067, 0.330, 0.133])
}
