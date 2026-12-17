import AVFoundation

/// Пишет микрофон и сразу переводит звук в 16 кГц моно Float32 — формат, который ждёт Whisper.
/// Попутно считает громкость 20-мс кадров: по ним LiveTranscription ищет паузы,
/// не пересчитывая всю запись каждые 400 мс.
///
/// Звук приходит в отдельном потоке аудио, поэтому всё, что он трогает, — под замком.
/// start() и stop() зовутся из главного потока.
final class AudioRecorder: @unchecked Sendable {
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(PCM.sampleRate), channels: 1, interleaved: false)!

    // Под lock: пишет поток аудио, читает главный.
    private let lock = NSLock()
    private var samples: [Float] = []
    private var energies: [Float] = []
    private var frameSum: Float = 0
    private var frameFill = 0
    private var currentLevel: Float = 0
    /// Номер записи: буферы, опоздавшие от прошлой записи, отбрасываются.
    private var generation = 0

    // Только главный поток.
    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private(set) var isRecording = false
    private var startedAt = Date()
    /// Микрофон пропал посреди записи, и переподключиться не вышло.
    var onInterruption: (@MainActor () -> Void)?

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

    /// Громкость всех законченных 20-мс кадров записи.
    func frameEnergies() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return energies
    }

    func start() throws {
        guard !isRecording else { return }
        lock.lock()
        generation += 1
        let gen = generation
        samples.removeAll(keepingCapacity: true)
        energies.removeAll(keepingCapacity: true)
        frameSum = 0
        frameFill = 0
        currentLevel = 0
        lock.unlock()

        try startEngine(generation: gen)
        restarts = 0
        startedAt = Date()
        isRecording = true
    }

    /// Сколько раз за эту запись пришлось переподключать микрофон.
    private var restarts = 0

    /// Новый движок на каждую запись: так подхватывается смена микрофона (AirPods и т. п.).
    private func startEngine(generation gen: Int) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
            throw AppError("Микрофон не найден или нет доступа к нему.")
        }
        guard let converter = AVAudioConverter(from: inFormat, to: targetFormat) else {
            throw AppError("Не получилось настроить преобразование звука.")
        }
        let target = targetFormat
        input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buffer, _ in
            self?.append(buffer, converter: converter, target: target, generation: gen)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw AppError("Микрофон не включился: \(error.localizedDescription)")
        }
        // Устройство сменилось (AirPods переключились в режим гарнитуры, микрофон отключили):
        // движок при этом останавливается сам.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.deviceChanged(generation: gen) }
        }
        self.engine = engine
    }

    private func stopEngine() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    /// Переподключаем микрофон и пишем дальше в ту же запись. Не вышло — останавливаемся
    /// с тем, что уже записано (onInterruption).
    @MainActor
    private func deviceChanged(generation gen: Int) {
        guard isRecording else { return }
        stopEngine()
        restarts += 1
        do {
            guard restarts <= 3 else { throw AppError("микрофон переключается раз за разом") }
            try startEngine(generation: gen)
            Log.write("Звуковое устройство сменилось во время записи — микрофон переподключён")
        } catch {
            Log.write("Микрофон пропал во время записи: \(error.localizedDescription)")
            onInterruption?()
        }
    }

    /// Останавливает запись и возвращает сэмплы (16 кГц, моно) и длительность в секундах.
    func stop() -> (samples: [Float], seconds: Double) {
        guard isRecording else { return ([], 0) }
        stopEngine()
        isRecording = false

        lock.lock(); defer { lock.unlock() }
        generation += 1
        currentLevel = 0
        let result = samples
        // Память под запись больше не держим.
        samples = []
        energies = []
        return (result, Date().timeIntervalSince(startedAt))
    }

    /// Поток аудио: переводит буфер в 16 кГц моно и дописывает к записи.
    private func append(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter,
                        target: AVAudioFormat, generation gen: Int) {
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }

        let fed = FedFlag()
        nonisolated(unsafe) let input = buffer
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if fed.value {
                inputStatus.pointee = .noDataNow
                return nil
            }
            fed.value = true
            inputStatus.pointee = .haveData
            return input
        }
        guard status != .error, let channel = out.floatChannelData else { return }
        let chunk = UnsafeBufferPointer(start: channel[0], count: Int(out.frameLength))
        let rms = PCM.rms(chunk)

        lock.lock(); defer { lock.unlock() }
        guard gen == generation else { return }
        samples.append(contentsOf: chunk)
        currentLevel = rms
        // Громкость 20-мс кадров — так же, как Segmenter.frameEnergies по всей записи.
        let frameLength = Segmenter.frameLength
        for s in chunk {
            frameSum += s * s
            frameFill += 1
            if frameFill == frameLength {
                energies.append((frameSum / Float(frameLength)).squareRoot())
                frameSum = 0
                frameFill = 0
            }
        }
    }

    /// Флаг «буфер уже отдан конвертеру» (класс, чтобы его можно было менять внутри блока).
    private final class FedFlag: @unchecked Sendable { var value = false }
}
