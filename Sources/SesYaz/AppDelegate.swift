import AppKit
import AVFoundation
import ApplicationServices

enum AppState {
    case idle
    case recording(structured: Bool)
    case processing(structured: Bool)
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = ConfigStore()
    private let hotkeys = HotkeyMonitor()
    private let recorder = AudioRecorder()
    private let overlay = OverlayController()
    /// Распознавание, которое идёт прямо во время записи.
    private var live: LiveTranscription?
    private var whisper: WhisperService!
    private var structurer: PromptStructurer!

    private var statusItem: NSStatusItem!
    private var state: AppState = .idle
    private var statusLine = "Загружаю модель распознавания…"
    private var lastText = ""
    private var lastError: String?
    private var errorVisibleUntil = Date.distantPast
    private var tapRetryTask: Task<Void, Never>?
    private var ollamaModels: [String] = []

    // MARK: - Запуск

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.load()
        whisper = WhisperService(config: store.config)
        structurer = PromptStructurer(config: store.config)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        refreshIcon()

        if let e = store.lastError { report(e) }

        hotkeys.onStart = { [weak self] structured in self?.beginRecording(structured: structured) }
        hotkeys.onModeChange = { [weak self] structured in self?.modeChanged(structured: structured) }
        hotkeys.onStop = { [weak self] structured in self?.finishRecording(structured: structured) }
        hotkeys.onCancel = { [weak self] in self?.cancelRecording() }
        let recorder = self.recorder
        overlay.levelProvider = { recorder.level }
        applyConfigToServices()
        overlay.start()

        requestPermissions()
        startHotkeys()
        warmUpWhisper()
        refreshOllamaModels()
        Log.write("SəsYaz запущен")
    }

    func applicationWillTerminate(_ notification: Notification) {
        live?.cancel()
        whisper?.stopServer()
    }

    private func applyConfigToServices() {
        let cfg = store.config
        whisper.config = cfg
        structurer.config = cfg
        hotkeys.trigger = cfg.triggerKey
        hotkeys.modifier = cfg.structureModifier
        overlay.position = cfg.overlayPosition
        overlay.alwaysVisible = cfg.overlayAlwaysVisible
    }

    private func warmUpWhisper() {
        statusLine = "Загружаю модель распознавания…"
        refreshIcon()
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.whisper.ensureServer()
                self.statusLine = "Готово"
            } catch {
                self.report(error.localizedDescription)
            }
            self.refreshIcon()
        }
    }

    // MARK: - Разрешения

    private func requestPermissions() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            Task { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        case .denied, .restricted:
            report("Нет доступа к микрофону. Включите SəsYaz в Настройках → Конфиденциальность и безопасность → Микрофон.")
        default:
            break
        }
        if !CGPreflightListenEventAccess() {
            CGRequestListenEventAccess()
        }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private func startHotkeys() {
        if hotkeys.start() { return }
        statusLine = "Нужен «Мониторинг ввода», чтобы слышать клавишу"
        refreshIcon()
        tapRetryTask?.cancel()
        tapRetryTask = Task { [weak self] in
            var attempts = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self else { return }
                attempts += 1
                if self.hotkeys.start() {
                    self.statusLine = "Готово"
                    self.refreshIcon()
                    return
                }
                if attempts == 5 {
                    // macOS часто применяет «Мониторинг ввода» только после перезапуска.
                    self.statusLine = "Включили «Мониторинг ввода»? Перезапустите приложение из меню"
                    self.refreshIcon()
                }
            }
        }
    }

    // MARK: - Запись и обработка

    private func beginRecording(structured: Bool) {
        guard case .idle = state else { return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            report("Нет доступа к микрофону. Откройте меню SəsYaz → Разрешения → Микрофон.")
            overlay.flashWarning("Нет доступа к микрофону")
            requestPermissions()
            return
        }
        do {
            try recorder.start()
        } catch {
            report(error.localizedDescription)
            overlay.flashWarning("Микрофон не включился")
            return
        }
        if store.config.splitByPauses {
            // Куски между паузами распознаются сразу, пока клавиша ещё зажата.
            let recorder = self.recorder
            let session = LiveTranscription(whisper: whisper, config: store.config) { recorder.snapshot(from: $0) }
            session.start()
            live = session
        }
        if structured { structurer.warmUp() }
        setState(.recording(structured: structured))
        overlay.showRecording(structured: structured)
        sound("Tink")
    }

    private func modeChanged(structured: Bool) {
        guard case .recording = state else { return }
        if structured { structurer.warmUp() }
        setState(.recording(structured: structured))
        overlay.showRecording(structured: structured)
    }

    private func cancelRecording() {
        guard case .recording = state else { return }
        _ = recorder.stop()
        live?.cancel()
        live = nil
        overlay.cancel()
        setState(.idle)
    }

    private func finishRecording(structured: Bool) {
        guard case .recording = state else { return }
        let (samples, seconds) = recorder.stop()
        let session = live
        live = nil
        let cfg = store.config

        if seconds < cfg.minRecordingSeconds || samples.count < 4_000 {
            session?.cancel() // слишком короткое нажатие — не диктовка
            overlay.cancel()
            setState(.idle)
            return
        }
        if AudioRecorder.rms(samples) < cfg.silenceRMSThreshold {
            session?.cancel()
            statusLine = "Тишина: нечего распознавать"
            overlay.flashWarning("Тишина: нечего распознавать")
            setState(.idle)
            return
        }

        sound("Pop")
        setState(.processing(structured: structured))
        overlay.showProcessing(prompt: false)

        Task { [weak self] in
            guard let self else { return }
            let released = Date()
            do {
                let raw: String
                if let session {
                    raw = try await session.finish(samples: samples)
                } else {
                    raw = try await self.whisper.transcribe(samples: samples)
                }
                let elapsed = Date().timeIntervalSince(released)
                Log.write(String(format: "Распознано через %.1f с после отпускания (%.1f с речи): %@",
                                 elapsed, seconds, raw))
                Recordings.save(samples: samples, text: raw,
                                details: (session?.report ?? []) + [String(format: "Ждали после отпускания: %.1f с", elapsed)],
                                keep: cfg.keepRecordings)
                guard !raw.isEmpty else {
                    self.statusLine = "Речь не распознана"
                    self.overlay.flashWarning("Речь не распознана")
                    self.setState(.idle)
                    return
                }

                var output = raw
                var structureFailed = false
                if structured {
                    self.overlay.showProcessing(prompt: true)
                    do {
                        output = try await self.structurer.structure(raw)
                        Log.write("Промпт готов: \(output)")
                    } catch {
                        // Слова не теряем: вставляем как есть и говорим, что случилось.
                        structureFailed = true
                        self.report("Промпт не получился, вставил текст без обработки. \(error.localizedDescription)")
                    }
                }

                self.lastText = output
                let pasted = Paster.paste(output,
                                          restoreClipboard: cfg.restoreClipboard,
                                          pressEnter: cfg.pressEnterAfterPaste)
                if pasted {
                    let wait = Date().timeIntervalSince(released)
                    self.statusLine = String(format: "Вставлено (%.1f с)", wait)
                    if structureFailed {
                        self.overlay.flashWarning("Промпт не получился, вставил текст как есть")
                    } else {
                        self.overlay.flashDone()
                    }
                } else {
                    self.report("Текст в буфере обмена, нажмите ⌘V. Чтобы вставлялось само, включите SəsYaz в «Универсальный доступ».")
                    self.overlay.flashWarning("Текст в буфере обмена — нажмите ⌘V")
                }
            } catch {
                self.report(error.localizedDescription)
                self.overlay.flashWarning("Не получилось распознать — подробности в меню")
            }
            self.setState(.idle)
        }
    }

    // MARK: - Состояние и иконка

    private func setState(_ new: AppState) {
        state = new
        refreshIcon()
    }

    private func report(_ message: String) {
        lastError = message
        statusLine = "Ошибка (подробности в меню)"
        errorVisibleUntil = Date().addingTimeInterval(8)
        Log.write("Ошибка: \(message)")
        sound("Basso")
        refreshIcon()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_200_000_000)
            self?.refreshIcon()
        }
    }

    private func refreshIcon() {
        guard let button = statusItem?.button else { return }
        var symbol = "mic"
        var tint: NSColor? = nil
        switch state {
        case .idle:
            if Date() < errorVisibleUntil { symbol = "exclamationmark.triangle"; tint = .systemYellow }
        case .recording(let structured):
            symbol = structured ? "sparkles" : "mic.fill"
            tint = .systemRed
        case .processing(let structured):
            symbol = structured ? "wand.and.stars" : "waveform"
            tint = .systemOrange
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "SəsYaz")
        image?.isTemplate = true // contentTintColor красит только шаблонные картинки
        button.image = image
        button.contentTintColor = tint
        button.toolTip = "SəsYaz — \(statusLine)"
    }

    private func sound(_ name: String) {
        guard store.config.playSounds else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    // MARK: - Меню

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let cfg = store.config

        info(menu, "SəsYaz — \(statusLine)")
        if let e = lastError {
            let item = NSMenuItem(title: "Последняя ошибка: \(e.prefix(90))…", action: #selector(showLastError), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        if !lastText.isEmpty {
            action(menu, "Скопировать последний текст", #selector(copyLastText))
        }
        menu.addItem(.separator())

        info(menu, "Держите \(cfg.triggerKey.title): текст как есть")
        info(menu, "\(cfg.triggerKey.title) + \(cfg.structureModifier.title): готовый промпт")
        menu.addItem(.separator())

        submenu(menu, "Клавиша записи",
                TriggerKey.allCases.map { ($0.rawValue, $0.title) },
                selected: cfg.triggerKey.rawValue, #selector(setTrigger(_:)))
        submenu(menu, "Вторая клавиша (промпт)",
                StructureModifier.allCases.map { ($0.rawValue, $0.title) },
                selected: cfg.structureModifier.rawValue, #selector(setModifier(_:)))
        // Языки речи: любое сочетание az / ru / en.
        let langs = NSMenu()
        for lang in SpeechLanguage.allCases {
            let item = NSMenuItem(title: lang.title, action: #selector(toggleLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = lang.rawValue
            item.state = cfg.enabledLanguages.contains(lang.rawValue) ? .on : .off
            langs.addItem(item)
        }
        langs.addItem(.separator())
        let split = NSMenuItem(title: "Смешанная речь: язык по каждому куску между паузами",
                               action: #selector(toggleSplit), keyEquivalent: "")
        split.target = self
        split.state = cfg.splitByPauses ? .on : .off
        langs.addItem(split)
        let enabled = SpeechLanguage.allCases.filter { cfg.enabledLanguages.contains($0.rawValue) }.map(\.rawValue)
        let langsItem = NSMenuItem(title: "Языки речи: " + enabled.joined(separator: " + "), action: nil, keyEquivalent: "")
        langsItem.submenu = langs
        menu.addItem(langsItem)

        // Модель распознавания: все ggml-*.bin из папки моделей.
        let currentModel = Paths.expand(cfg.whisperModelPath)
        var modelOptions = Self.whisperModelFiles().map { ($0.path, $0.lastPathComponent) }
        if !modelOptions.contains(where: { $0.0 == currentModel }) {
            modelOptions.insert((currentModel, (currentModel as NSString).lastPathComponent + " (нет файла)"), at: 0)
        }
        submenu(menu, "Модель распознавания", modelOptions, selected: currentModel, #selector(setWhisperModel(_:)))

        // Модель для промптов: всё, что скачано в Ollama.
        var llmOptions = ollamaModels.map { ($0, $0) }
        if !ollamaModels.contains(cfg.ollamaModel) { llmOptions.insert((cfg.ollamaModel, cfg.ollamaModel), at: 0) }
        submenu(menu, "Модель для промптов", llmOptions, selected: cfg.ollamaModel, #selector(setOllamaModel(_:)))
        refreshOllamaModels()

        submenu(menu, "Язык промпта",
                [("ru", "Русский"), ("en", "English"), ("same", "Как говорил")],
                selected: cfg.promptLanguage, #selector(setPromptLanguage(_:)))

        let enter = action(menu, "Нажимать Enter после вставки", #selector(toggleEnter))
        enter.state = cfg.pressEnterAfterPaste ? .on : .off
        let sounds = action(menu, "Звуки", #selector(toggleSounds))
        sounds.state = cfg.playSounds ? .on : .off
        let panelMenu = NSMenu()
        for pos in OverlayPosition.allCases {
            let item = action(panelMenu, pos.title, #selector(setOverlayPosition(_:)))
            item.representedObject = pos.rawValue
            item.state = pos == cfg.overlayPosition ? .on : .off
        }
        panelMenu.addItem(.separator())
        let always = action(panelMenu, "Видна всегда (маленькая капсула)", #selector(toggleOverlayAlways))
        always.state = cfg.overlayAlwaysVisible ? .on : .off
        let panelItem = NSMenuItem(title: "Панель на экране", action: nil, keyEquivalent: "")
        panelItem.submenu = panelMenu
        menu.addItem(panelItem)
        let keep = action(menu, "Сохранять последние 20 записей (для настройки)", #selector(toggleKeepRecordings))
        keep.state = cfg.keepRecordings > 0 ? .on : .off
        menu.addItem(.separator())

        let perms = NSMenu()
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        action(perms, (mic ? "✅ " : "❌ ") + "Микрофон", #selector(openMicSettings))
        action(perms, (CGPreflightListenEventAccess() ? "✅ " : "❌ ") + "Мониторинг ввода (клавиша)", #selector(openInputMonitoring))
        action(perms, (AXIsProcessTrusted() ? "✅ " : "❌ ") + "Универсальный доступ (вставка)", #selector(openAccessibility))
        action(perms, "Клавиатура: клавиша 🌐 → «Ничего не делать»", #selector(openKeyboardSettings))
        let permsItem = NSMenuItem(title: "Разрешения", action: nil, keyEquivalent: "")
        permsItem.submenu = perms
        menu.addItem(permsItem)

        action(menu, "Открыть настройки (config.json)", #selector(openConfig))
        action(menu, "Перечитать настройки", #selector(reloadConfig))
        action(menu, "Перезапустить распознавание", #selector(restartWhisper))
        action(menu, "Открыть логи", #selector(openLogs))
        action(menu, "Перезапустить приложение", #selector(relaunchApp))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func info(_ menu: NSMenu, _ title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }

    @discardableResult
    private func action(_ menu: NSMenu, _ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private func submenu(_ menu: NSMenu, _ title: String, _ options: [(String, String)],
                         selected: String, _ selector: Selector) {
        let sub = NSMenu()
        for (value, label) in options {
            let item = NSMenuItem(title: label, action: selector, keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = (value == selected) ? .on : .off
            sub.addItem(item)
        }
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.submenu = sub
        menu.addItem(parent)
    }

    // MARK: - Действия меню

    @objc private func setTrigger(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let key = TriggerKey(rawValue: raw) else { return }
        store.update { $0.triggerKey = key }
        applyConfigToServices()
    }

    @objc private func setModifier(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mod = StructureModifier(rawValue: raw) else { return }
        store.update { $0.structureModifier = mod }
        applyConfigToServices()
    }

    @objc private func toggleLanguage(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        var set = Set(store.config.enabledLanguages)
        if set.contains(value) {
            guard set.count > 1 else { return } // хотя бы один язык должен остаться
            set.remove(value)
        } else {
            set.insert(value)
        }
        let ordered = SpeechLanguage.allCases.map(\.rawValue).filter { set.contains($0) }
        store.update { $0.enabledLanguages = ordered }
        applyConfigToServices()
    }

    @objc private func toggleSplit() {
        store.update { $0.splitByPauses.toggle() }
        applyConfigToServices()
    }

    @objc private func setWhisperModel(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String,
              path != Paths.expand(store.config.whisperModelPath) else { return }
        store.update { $0.whisperModelPath = path }
        applyConfigToServices()
        restartWhisper()
    }

    @objc private func setOllamaModel(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        store.update { $0.ollamaModel = name }
        applyConfigToServices()
    }

    private static func whisperModelFiles() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: Paths.models, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix("ggml-") && $0.pathExtension == "bin" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Обновляет список моделей Ollama для следующего открытия меню.
    private func refreshOllamaModels() {
        Task { [weak self] in
            guard let self else { return }
            let names = await self.structurer.installedModels()
            if !names.isEmpty { self.ollamaModels = names }
        }
    }

    @objc private func setPromptLanguage(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        store.update { $0.promptLanguage = value }
        applyConfigToServices()
    }

    @objc private func toggleEnter() {
        store.update { $0.pressEnterAfterPaste.toggle() }
        applyConfigToServices()
    }

    @objc private func toggleSounds() {
        store.update { $0.playSounds.toggle() }
    }

    @objc private func toggleOverlayAlways() {
        store.update { $0.overlayAlwaysVisible.toggle() }
        applyConfigToServices()
    }

    @objc private func toggleKeepRecordings() {
        store.update { $0.keepRecordings = $0.keepRecordings > 0 ? 0 : 20 }
    }

    @objc private func setOverlayPosition(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let pos = OverlayPosition(rawValue: raw) else { return }
        store.update { $0.overlayPosition = pos }
        applyConfigToServices()
    }

    @objc private func copyLastText() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(lastText, forType: .string)
    }

    @objc private func showLastError() {
        guard let e = lastError else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "SəsYaz"
        alert.informativeText = e
        alert.runModal()
    }

    @objc private func openConfig() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-t", Paths.configFile.path]
        try? p.run()
    }

    @objc private func reloadConfig() {
        let old = store.config
        store.load()
        if let e = store.lastError { report(e) }
        applyConfigToServices()
        let new = store.config
        let serverChanged = old.whisperServerPath != new.whisperServerPath
            || old.whisperModelPath != new.whisperModelPath
            || old.whisperPort != new.whisperPort
            || old.whisperHost != new.whisperHost
            || old.whisperThreads != new.whisperThreads
        if serverChanged { restartWhisper() }
    }

    @objc private func restartWhisper() {
        statusLine = "Перезапускаю распознавание…"
        refreshIcon()
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.whisper.restartServer()
                self.statusLine = "Готово"
                self.lastError = nil
            } catch {
                self.report(error.localizedDescription)
            }
            self.refreshIcon()
        }
    }

    @objc private func relaunchApp() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", path]
        try? p.run()
        NSApp.terminate(nil)
    }

    @objc private func openLogs() {
        try? FileManager.default.createDirectory(at: Paths.logs, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Paths.logs)
    }

    private func openSettings(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openMicSettings() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            Task { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        } else {
            openSettings("Privacy_Microphone")
        }
    }

    @objc private func openInputMonitoring() {
        CGRequestListenEventAccess()
        openSettings("Privacy_ListenEvent")
    }

    @objc private func openAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        openSettings("Privacy_Accessibility")
    }

    @objc private func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
