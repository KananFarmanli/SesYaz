import Foundation

/// Звук в формате, который ждёт Whisper: 16 кГц, моно, Float32 от −1 до 1.
enum PCM {
    static let sampleRate = 16_000

    static func seconds(_ sampleCount: Int) -> Double {
        Double(sampleCount) / Double(sampleRate)
    }

    static func sampleCount(seconds: Double) -> Int {
        Int(seconds * Double(sampleRate))
    }

    /// Громкость (RMS).
    static func rms<C: Collection>(_ samples: C) -> Float where C.Element == Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return (sum / Float(samples.count)).squareRoot()
    }

    /// WAV 16 бит PCM, моно.
    static func wavData(_ samples: [Float], sampleRate: Int = PCM.sampleRate) -> Data {
        let pcm: [Int16] = samples.map { s in
            guard s.isFinite else { return 0 }
            return Int16(max(-1, min(1, s)) * 32767)
        }
        let dataSize = pcm.count * 2
        var data = Data(capacity: 44 + dataSize)

        func str(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }

        str("RIFF"); u32(UInt32(36 + dataSize)); str("WAVE")
        str("fmt "); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        str("data"); u32(UInt32(dataSize))
        // macOS на Apple Silicon и Intel — little-endian, поэтому байты пишем как есть.
        pcm.withUnsafeBytes { raw in data.append(contentsOf: raw) }
        return data
    }
}
