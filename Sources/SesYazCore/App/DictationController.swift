import AppKit

/// Весь сценарий диктовки: зажали клавишу → запись → распознавание → (промпт) → вставка.
@MainActor
final class DictationController {
    enum Phase: Equatable {
        case idle
        case recording(structured: Bool)
        case processing(structured: Bool)
    }

    /// Записанный звук и режим, в котором его записали.
    struct Capture {
        let samples: [Float]
        let seconds: Double
        let structured: Bool
    }

    private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { onPhaseChange?() } }
    }
    var onPhaseChange: (() -> Void)?
    /// Последний вставленный текст (пункт меню «Скопировать последний текст»).
    private(set) var lastText = ""
    /// Запись, которую не удалось распознать: её можно повторить из меню.
    private(set) var failedRecording: Capture? {
        didSet { onPhaseChange?() }
    }

    var config: Config

    private let recorder: AudioRecorder
    private let transcriber: WhisperTranscriber
    private let ollama: OllamaClient
    private let overlay: OverlayController
    private let status: AppStatus

    /// Распознавание, которое идёт прямо во время записи.
    private var live: LiveTranscription?
    /// Тот же сеанс после отпускания клавиши — чтобы его можно было отменить.
    private var finishing: LiveTranscription?
    private var processing: Task<Void, Never>?
    private var recordingLimit: Task<Void, Never>?

    init(config: Config, recorder: AudioRecorder, transcriber: WhisperTranscriber,
         ollama: OllamaClient, overlay: OverlayController, status: AppStatus) {
        self.config = config
        self.recorder = recorder
        self.transcriber = transcriber
        self.ollama = ollama
        self.overlay = overlay
        self.status = status
        recorder.onInterruption = { [weak self] in self?.microphoneChanged() }
    }

    func handle(_ action: HotkeyStateMachine.Action) {
        switch action {
        case .start(let structured): beginRecording(structured: structured)
        case .modeChange(let structured): modeChanged(structured: structured)
        case .stop(let structured): finishRecording(structured: structured)
        case .cancel: cancelRecording()
        case .switchLanguage: break // язык переключает AppDelegate: это настройка, а не запись
        }
    }

    // MARK: - Запись

    private func beginRecording(structured: Bool) {
        switch phase {
        case .recording:
            return
        case .processing:
            // Раньше такое нажатие молча терялось — и вместе с ним всё, что успели сказать.
            status.sound("Funk")
            overlay.flashNotice("Ещё обрабатываю прошлую запись — подождите")
            return
        case .idle:
            break
        }
        guard Permissions.microphone else {
            if Permissions.microphoneDenied {
                status.report("Нет доступа к микрофону. Откройте меню SəsYaz → Разрешения → Микрофон.")
            } else {
                Permissions.requestMicrophone()
            }
            overlay.flashWarning("Нет доступа к микрофону")
            return
        }
        do {
            try recorder.start()
        } catch {
            status.report(error.localizedDescription)
            overlay.flashWarning("Микрофон не включился")
            return
        }
        transcriber.warmUp()
        if config.splitByPauses {
            // Куски между паузами распознаются сразу, пока клавиша ещё зажата.
            let recorder = self.recorder
            let session = LiveTranscription(
                transcriber: transcriber, config: config,
                source: .init(samples: { recorder.snapshot(from: $0) },
                              frameEnergies: { recorder.frameEnergies() }))
            session.start()
            live = session
        }
        if structured { ollama.warmUp() }
        phase = .recording(structured: structured)
        overlay.showRecording(structured: structured)
        status.sound("Tink")
        startRecordingLimit()
    }

    private func modeChanged(structured: Bool) {
        guard case .recording = phase else { return }
        if structured { ollama.warmUp() }
        phase = .recording(structured: structured)
        overlay.showRecording(structured: structured)
    }

    /// Шорткат вместо диктовки, сон, блокировка экрана.
    func cancelRecording() {
        guard case .recording = phase else { return }
        recordingLimit?.cancel()
        _ = recorder.stop()
        live?.cancel()
        live = nil
        overlay.cancel()
        phase = .idle
    }

    /// Защита от «вечной» записи, если отпускание клавиши потерялось.
    private func startRecordingLimit() {
        recordingLimit?.cancel()
        let limit = config.maxRecordingSeconds
        recordingLimit = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
            guard let self, !Task.isCancelled, case .recording(let structured) = self.phase else { return }
            Log.write("Запись дольше \(Int(limit)) с — останавливаю")
            self.finishRecording(structured: structured)
        }
    }

    /// Микрофон отключился посреди записи: распознаём то, что успели записать.
    private func microphoneChanged() {
        guard case .recording(let structured) = phase else { return }
        Log.write("Микрофон сменился или отключился во время записи")
        finishRecording(structured: structured)
    }

    private func finishRecording(structured: Bool) {
        guard case .recording = phase else { return }
        recordingLimit?.cancel()
        let (samples, seconds) = recorder.stop()
        let session = live
        live = nil

        switch RecordingGate.verdict(samples: samples, seconds: seconds,
                                     minSeconds: config.minRecordingSeconds,
                                     silenceThreshold: config.silenceRMSThreshold) {
        case .accidental:
            session?.cancel()
            overlay.cancel()
            phase = .idle
            return
        case .silence:
            session?.cancel()
            status.set("Тишина: нечего распознавать")
            overlay.flashWarning("Тишина: нечего распознавать")
            phase = .idle
            return
        case .speech:
            break
        }

        status.sound("Pop")
        start(Capture(samples: samples, seconds: seconds, structured: structured), session: session)
    }

    // MARK: - Обработка

    /// Повторить распознавание записи, которая не получилась (пункт меню).
    func retryFailed() {
        guard case .idle = phase, let failed = failedRecording else { return }
        start(failed, session: nil)
    }

    /// Отменить распознавание или промпт, которые идут слишком долго (пункт меню).
    func cancelProcessing() {
        guard case .processing = phase else { return }
        finishing?.cancel()
        processing?.cancel()
    }

    private func start(_ recording: Capture, session: LiveTranscription?) {
        phase = .processing(structured: recording.structured)
        finishing = session
        if transcriber.isServerReady {
            overlay.showProcessing(prompt: false)
        } else {
            overlay.showProcessing(prompt: false, note: "Загружаю модель распознавания…")
        }
        processing = Task { [weak self] in
            await self?.process(recording, session: session)
            guard let self else { return }
            self.finishing = nil
            self.processing = nil
            self.phase = .idle
        }
    }

    private func process(_ recording: Capture, session: LiveTranscription?) async {
        let released = Date()
        let cfg = config

        // 1. Распознавание.
        let raw: String
        do {
            raw = try await transcribe(recording.samples, session: session)
        } catch {
            if Task.isCancelled { return cancelled() }
            failedRecording = recording
            Recordings.save(samples: recording.samples, text: "(не распознано)",
                            details: [error.localizedDescription], keep: cfg.keepRecordings)
            status.report("\(error.localizedDescription)\nЗапись сохранена: меню → «Повторить распознавание».")
            overlay.flashWarning("Не получилось распознать — можно повторить из меню")
            return
        }
        if Task.isCancelled { return cancelled() }
        failedRecording = nil

        let elapsed = Date().timeIntervalSince(released)
        Log.write(String(format: "Распознано через %.1f с после отпускания (%.1f с речи): %@",
                         elapsed, recording.seconds, raw))
        Recordings.save(samples: recording.samples, text: raw,
                        details: (session?.report ?? []) + [String(format: "Ждали после отпускания: %.1f с", elapsed)],
                        keep: cfg.keepRecordings)
        guard !raw.isEmpty else {
            status.set("Речь не распознана")
            overlay.flashWarning("Речь не распознана")
            return
        }

        // 2. Промпт (Fn + Shift).
        var output = raw
        var structureFailed = false
        if recording.structured {
            overlay.showProcessing(prompt: true)
            do {
                output = try await ollama.structure(raw)
                Log.write("Промпт готов: \(output)")
            } catch {
                if Task.isCancelled { return cancelled() }
                // Слова не теряем: вставляем как есть и говорим, что случилось.
                structureFailed = true
                status.report("Промпт не получился, вставил текст без обработки. \(error.localizedDescription)")
            }
        }
        if Task.isCancelled { return cancelled() }

        // 3. Вставка.
        lastText = output
        let pasted = Paster.paste(output, restoreClipboard: cfg.restoreClipboard,
                                  pressEnter: cfg.pressEnterAfterPaste)
        if pasted {
            status.set(String(format: "Вставлено (%.1f с)", Date().timeIntervalSince(released)))
            if structureFailed {
                overlay.flashWarning("Промпт не получился, вставил текст как есть")
            } else {
                overlay.flashDone()
            }
        } else {
            status.report("Текст в буфере обмена, нажмите ⌘V. Чтобы вставлялось само, включите SəsYaz в «Универсальный доступ».")
            overlay.flashWarning("Текст в буфере обмена — нажмите ⌘V")
        }
    }

    /// Распознавание с одной попыткой восстановления: если живое распознавание сломалось
    /// (например, whisper-server упал и перезапустился), распознаём всю запись целиком заново.
    private func transcribe(_ samples: [Float], session: LiveTranscription?) async throws -> String {
        guard let session else {
            return try await transcriber.transcribe(samples: samples)
        }
        do {
            return try await session.finish(samples: samples)
        } catch {
            if Task.isCancelled { throw error }
            Log.write("Живое распознавание не удалось (\(error.localizedDescription)) — распознаю запись целиком")
            return try await transcriber.transcribe(samples: samples)
        }
    }

    private func cancelled() {
        Log.write("Обработку отменили")
        status.set("Обработка отменена")
        overlay.cancel()
    }

    /// Приложение закрывается.
    func shutdown() {
        cancelRecording()
        cancelProcessing()
    }
}
