import AVFoundation

/// Пишет микрофон и сразу переводит звук в 16 кГц моно Float32 — формат, который ждёт Whisper.
final class AudioRecorder {
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var samples: [Float] = []
    private let lock = NSLock()
    private var currentLevel: Float = 0
    private(set) var isRecording = false
    private var startedAt = Date()

    /// Громкость последнего кусочка звука (RMS) — для индикатора на экране.
    var level: Float {
        lock.lock(); defer { lock.unlock() }
        return currentLevel
    }

    /// Копия того, что уже записано, начиная с сэмпла offset (запись при этом продолжается).
    func snapshot(from offset: Int) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        guard offset < samples.count else { return [] }
        return Array(samples[max(0, offset)...])
    }

    func start() throws {
        guard !isRecording else { return }
        lock.lock(); samples.removeAll(keepingCapacity: true); currentLevel = 0; lock.unlock()

        // Новый движок на каждую запись: так подхватывается смена микрофона (AirPods и т. п.).
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
            throw AppError("Микрофон не найден или нет доступа к нему.")
        }
        guard let converter = AVAudioConverter(from: inFormat, to: targetFormat) else {
            throw AppError("Не получилось настроить преобразование звука.")
        }
        self.converter = converter

        input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
        startedAt = Date()
        isRecording = true
    }

    /// Останавливает запись и возвращает сэмплы (16 кГц, моно) и длительность в секундах.
    func stop() -> (samples: [Float], seconds: Double) {
        guard isRecording, let engine else { return ([], 0) }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        isRecording = false
        lock.lock(); defer { lock.unlock() }
        currentLevel = 0
        return (samples, Date().timeIntervalSince(startedAt))
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        let fed = FedFlag()
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if fed.value {
                inputStatus.pointee = .noDataNow
                return nil
            }
            fed.value = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = out.floatChannelData else { return }
        let count = Int(out.frameLength)
        let chunk = UnsafeBufferPointer(start: channel[0], count: count)
        var sum: Float = 0
        for s in chunk { sum += s * s }
        let rms = count > 0 ? (sum / Float(count)).squareRoot() : 0
        lock.lock()
        samples.append(contentsOf: chunk)
        currentLevel = rms
        lock.unlock()
    }

    /// Флаг «буфер уже отдан конвертеру» (класс, чтобы его можно было менять внутри блока).
    private final class FedFlag { var value = false }

    // MARK: - Помощники

    static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return (sum / Float(samples.count)).squareRoot()
    }

    /// WAV 16 бит PCM, моно.
    static func wavData(_ samples: [Float], sampleRate: Int = 16_000) -> Data {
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
