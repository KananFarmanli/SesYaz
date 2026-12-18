import AppKit

/// Иконка в строке меню и само меню. Настройки меняет через ConfigStore — дальше они
/// расходятся по сервисам сами (AppDelegate.apply), поэтому пункты меню об этом не думают.
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    /// Действия, которые выполняет AppDelegate.
    struct Actions {
        let restartWhisper: () -> Void
        let reloadConfig: () -> Void
    }

    private let store: ConfigStore
    private let status: AppStatus
    private let dictation: DictationController
    private let ollama: OllamaClient
    private let actions: Actions
    private let statusItem: NSStatusItem
    /// Модели Ollama на момент последней проверки; nil — Ollama не отвечает.
    private var ollamaModels: [String]?
    private var ollamaChecked = false

    init(store: ConfigStore, status: AppStatus, dictation: DictationController,
         ollama: OllamaClient, actions: Actions) {
        self.store = store
        self.status = status
        self.dictation = dictation
        self.ollama = ollama
        self.actions = actions
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        refresh()
    }

    // MARK: - Иконка

    func refresh() {
        guard let button = statusItem.button else { return }
        var symbol = "mic"
        var tint: NSColor? = nil
        switch dictation.phase {
        case .idle:
            if status.showsErrorIcon { symbol = "exclamationmark.triangle"; tint = .systemYellow }
        case .recording(let structured):
            symbol = structured ? "sparkles" : "mic.fill"
            tint = .systemRed
        case .processing(let structured):
            symbol = structured ? "wand.and.stars" : "waveform"
            tint = .systemOrange
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "SəsYaz — \(status.line)")
        image?.isTemplate = true // contentTintColor красит только шаблонные картинки
        button.image = image
        button.contentTintColor = tint
        button.toolTip = "SəsYaz — \(status.line)"
    }

    /// Обновляет список моделей Ollama для следующего открытия меню.
    func refreshOllamaModels() {
        Task { [weak self] in
            guard let self else { return }
            self.ollamaModels = await self.ollama.installedModels()
            self.ollamaChecked = true
        }
    }

    // MARK: - Меню

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let cfg = store.config

        info(menu, "SəsYaz — \(status.line)")
        if let e = status.lastError {
            let short = e.count > 90 ? String(e.prefix(90)) + "…" : e
            action(menu, "Последняя ошибка: \(short.replacingOccurrences(of: "\n", with: " "))", #selector(showLastError))
        }
        if let failed = dictation.failedRecording, case .idle = dictation.phase {
            action(menu, String(format: "Повторить распознавание (%.0f с записи)", failed.seconds), #selector(retryFailed))
        }
        if case .processing = dictation.phase {
            action(menu, "Отменить обработку", #selector(cancelProcessing))
        }
        if !dictation.lastText.isEmpty {
            action(menu, "Скопировать последний текст", #selector(copyLastText))
        }
        menu.addItem(.separator())

        info(menu, "Держите \(cfg.triggerKey.title): текст как есть")
        info(menu, "\(cfg.triggerKey.title) + \(cfg.structureModifier.title): готовый промпт")
        if cfg.enabledLanguages.count > 1 {
            info(menu, "Дважды \(cfg.triggerKey.title): сменить язык")
        }
        if ollamaChecked && ollamaModels == nil {
            info(menu, "⚠︎ Ollama не отвечает — промпты не получатся")
        } else if let models = ollamaModels, !models.contains(cfg.ollamaModel) {
            info(menu, "⚠︎ В Ollama нет модели \(cfg.ollamaModel)")
        }
        menu.addItem(.separator())

        addLanguagesMenu(menu, cfg)
        submenu(menu, "Клавиша записи",
                TriggerKey.allCases.map { ($0.rawValue, $0.title) },
                selected: cfg.triggerKey.rawValue, #selector(setTrigger(_:)))
        submenu(menu, "Вторая клавиша (промпт)",
                StructureModifier.allCases.map { ($0.rawValue, $0.title) },
                selected: cfg.structureModifier.rawValue, #selector(setModifier(_:)))

        // Модель распознавания: все ggml-*.bin из папки моделей.
        let currentModel = Paths.expand(cfg.whisperModelPath)
        var modelOptions = Self.whisperModelFiles().map { ($0.path, $0.lastPathComponent) }
        if !modelOptions.contains(where: { $0.0 == currentModel }) {
            modelOptions.insert((currentModel, (currentModel as NSString).lastPathComponent + " (нет файла)"), at: 0)
        }
        submenu(menu, "Модель распознавания", modelOptions, selected: currentModel, #selector(setWhisperModel(_:)))
        if cfg.startWhisperServer { addUnloadMenu(menu, cfg) }

        // Модель для промптов: всё, что скачано в Ollama.
        var llmOptions = (ollamaModels ?? []).map { ($0, $0) }
        if !(ollamaModels ?? []).contains(cfg.ollamaModel) { llmOptions.insert((cfg.ollamaModel, cfg.ollamaModel), at: 0) }
        submenu(menu, "Модель для промптов", llmOptions, selected: cfg.ollamaModel, #selector(setOllamaModel(_:)))
        addKeepAliveMenu(menu, cfg)
        refreshOllamaModels()

        submenu(menu, "Язык промпта",
                PromptLanguage.allCases.map { ($0.rawValue, $0.title) },
                selected: cfg.promptLanguage.rawValue, #selector(setPromptLanguage(_:)))

        action(menu, "Нажимать Enter после вставки", #selector(toggleEnter)).state = cfg.pressEnterAfterPaste ? .on : .off
        action(menu, "Звуки", #selector(toggleSounds)).state = cfg.playSounds ? .on : .off
        addOverlayMenu(menu, cfg)
        action(menu, "Сохранять последние \(Self.defaultKeptRecordings) записей (для настройки)",
               #selector(toggleKeepRecordings)).state = cfg.keepRecordings > 0 ? .on : .off
        menu.addItem(.separator())

        addPermissionsMenu(menu)
        action(menu, "Открыть настройки (config.json)", #selector(openConfig))
        action(menu, "Перечитать настройки", #selector(reloadConfig))
        action(menu, "Перезапустить распознавание", #selector(restartWhisper))
        action(menu, "Открыть логи", #selector(openLogs))
        action(menu, "Перезапустить приложение", #selector(relaunchApp))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private static let defaultKeptRecordings = 20

    /// «Язык: Русский» — на каком языке диктовать, и вложенное меню «Языки на выбор».
    private func addLanguagesMenu(_ menu: NSMenu, _ cfg: Config) {
        let current = cfg.effectiveDictationLanguage
        let codes = cfg.enabledLanguages.map(\.rawValue).joined(separator: " + ")
        let langs = NSMenu()
        for lang in cfg.enabledLanguages {
            let item = action(langs, lang.title, #selector(setDictationLanguage(_:)))
            item.representedObject = DictationLanguage.only(lang).rawValue
            item.state = current == .only(lang) ? .on : .off
        }
        if cfg.enabledLanguages.count > 1 {
            let item = action(langs, "Определять сам (\(codes))", #selector(setDictationLanguage(_:)))
            item.representedObject = DictationLanguage.auto.rawValue
            item.state = current == .auto ? .on : .off
            info(langs, "Сменить: кнопки на панели или дважды \(cfg.triggerKey.title)")
        }
        langs.addItem(.separator())

        // Какие языки вообще предлагать: кнопки на панели и выбор для «определять сам».
        let available = NSMenu()
        for lang in SpeechLanguage.allCases {
            let item = action(available, lang.title, #selector(toggleLanguage(_:)))
            item.representedObject = lang.rawValue
            item.state = cfg.enabledLanguages.contains(lang) ? .on : .off
        }
        available.addItem(.separator())
        action(available, "Смешанная речь: язык по каждому куску между паузами", #selector(toggleSplit))
            .state = cfg.splitByPauses ? .on : .off
        let availableItem = NSMenuItem(title: "Языки на выбор: \(codes)", action: nil, keyEquivalent: "")
        availableItem.submenu = available
        langs.addItem(availableItem)

        let title: String
        switch current {
        case .auto: title = "Язык: определять сам (\(codes))"
        case .only(let lang): title = "Язык: \(lang.title)"
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = langs
        menu.addItem(item)
    }

    /// Через сколько минут без диктовки освобождать память, занятую моделью распознавания.
    private func addUnloadMenu(_ menu: NSMenu, _ cfg: Config) {
        func label(_ minutes: Double) -> String {
            switch minutes {
            case 0: return "никогда"
            case 60...: return "через \((minutes / 60).formatted()) ч"
            default: return "через \(minutes.formatted()) мин"
            }
        }
        var choices: [Double] = [5, 10, 30, 60, 0]
        if !choices.contains(cfg.whisperUnloadMinutes) { choices.insert(cfg.whisperUnloadMinutes, at: 0) }
        let sub = NSMenu()
        info(sub, "Модель занимает ~3.5 ГБ, пока загружена")
        for minutes in choices {
            let title = minutes == 0 ? "Никогда (держать в памяти)" : "\(label(minutes).capitalizedFirst) без диктовки"
            let item = action(sub, title, #selector(setUnloadMinutes(_:)))
            item.representedObject = minutes
            item.state = minutes == cfg.whisperUnloadMinutes ? .on : .off
        }
        let item = NSMenuItem(title: "Выгружать модель из памяти: \(label(cfg.whisperUnloadMinutes))", action: nil, keyEquivalent: "")
        item.submenu = sub
        menu.addItem(item)
    }

    /// Сколько Ollama держит модель промптов (~5 ГБ) после промпта.
    private func addKeepAliveMenu(_ menu: NSMenu, _ cfg: Config) {
        var options = [("0", "Сразу после промпта"), ("1m", "Через 1 мин"),
                       ("10m", "Через 10 мин"), ("30m", "Через 30 мин")]
        if !options.contains(where: { $0.0 == cfg.ollamaKeepAlive }) {
            options.insert((cfg.ollamaKeepAlive, cfg.ollamaKeepAlive), at: 0)
        }
        let current = options.first { $0.0 == cfg.ollamaKeepAlive }?.1.lowercased() ?? cfg.ollamaKeepAlive
        submenu(menu, "Выгружать модель промптов: \(current)", options,
                selected: cfg.ollamaKeepAlive, #selector(setOllamaKeepAlive(_:)))
    }

    private func addOverlayMenu(_ menu: NSMenu, _ cfg: Config) {
        let panelMenu = NSMenu()
        for pos in OverlayPosition.allCases {
            let item = action(panelMenu, pos.title, #selector(setOverlayPosition(_:)))
            item.representedObject = pos.rawValue
            item.state = pos == cfg.overlayPosition ? .on : .off
        }
        panelMenu.addItem(.separator())
        action(panelMenu, "Видна всегда (маленькая капсула)", #selector(toggleOverlayAlways))
            .state = cfg.overlayAlwaysVisible ? .on : .off
        let item = NSMenuItem(title: "Панель на экране", action: nil, keyEquivalent: "")
        item.submenu = panelMenu
        menu.addItem(item)
    }

    private func addPermissionsMenu(_ menu: NSMenu) {
        let perms = NSMenu()
        action(perms, "Микрофон", #selector(openMicSettings)).state = Permissions.microphone ? .on : .off
        action(perms, "Мониторинг ввода (клавиша)", #selector(openInputMonitoring)).state = Permissions.inputMonitoring ? .on : .off
        action(perms, "Универсальный доступ (вставка)", #selector(openAccessibility)).state = Permissions.accessibility ? .on : .off
        perms.addItem(.separator())
        action(perms, "Клавиатура: клавиша 🌐 → «Ничего не делать»", #selector(openKeyboardSettings))
        let allGranted = Permissions.microphone && Permissions.inputMonitoring && Permissions.accessibility
        let item = NSMenuItem(title: allGranted ? "Разрешения" : "⚠︎ Разрешения", action: nil, keyEquivalent: "")
        item.submenu = perms
        menu.addItem(item)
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
            let item = action(sub, label, selector)
            item.representedObject = value
            item.state = (value == selected) ? .on : .off
        }
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.submenu = sub
        menu.addItem(parent)
    }

    private static func whisperModelFiles() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: Paths.models, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix("ggml-") && $0.pathExtension == "bin" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: - Действия меню

    @objc private func setTrigger(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let key = TriggerKey(rawValue: raw) else { return }
        store.update { $0.triggerKey = key }
    }

    @objc private func setModifier(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mod = StructureModifier(rawValue: raw) else { return }
        store.update { $0.structureModifier = mod }
    }

    @objc private func toggleLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let lang = SpeechLanguage(rawValue: raw) else { return }
        var set = Set(store.config.enabledLanguages)
        if set.contains(lang) {
            guard set.count > 1 else { return } // хотя бы один язык должен остаться
            set.remove(lang)
        } else {
            set.insert(lang)
        }
        store.update { $0.enabledLanguages = SpeechLanguage.allCases.filter(set.contains) }
    }

    @objc private func setDictationLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let choice = DictationLanguage(rawValue: raw) else { return }
        store.update { $0.dictationLanguage = choice }
    }

    @objc private func toggleSplit() {
        store.update { $0.splitByPauses.toggle() }
    }

    @objc private func setWhisperModel(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        store.update { $0.whisperModelPath = path } // сервер перезапустится сам (AppDelegate.apply)
    }

    @objc private func setUnloadMinutes(_ sender: NSMenuItem) {
        guard let minutes = sender.representedObject as? Double else { return }
        store.update { $0.whisperUnloadMinutes = minutes }
    }

    @objc private func setOllamaKeepAlive(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        store.update { $0.ollamaKeepAlive = value }
    }

    @objc private func setOllamaModel(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        store.update { $0.ollamaModel = name }
    }

    @objc private func setPromptLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let lang = PromptLanguage(rawValue: raw) else { return }
        store.update { $0.promptLanguage = lang }
    }

    @objc private func toggleEnter() {
        store.update { $0.pressEnterAfterPaste.toggle() }
    }

    @objc private func toggleSounds() {
        store.update { $0.playSounds.toggle() }
    }

    @objc private func toggleOverlayAlways() {
        store.update { $0.overlayAlwaysVisible.toggle() }
    }

    @objc private func toggleKeepRecordings() {
        store.update { $0.keepRecordings = $0.keepRecordings > 0 ? 0 : Self.defaultKeptRecordings }
    }

    @objc private func setOverlayPosition(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let pos = OverlayPosition(rawValue: raw) else { return }
        store.update { $0.overlayPosition = pos }
    }

    @objc private func retryFailed() {
        dictation.retryFailed()
    }

    @objc private func cancelProcessing() {
        dictation.cancelProcessing()
    }

    @objc private func copyLastText() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(dictation.lastText, forType: .string)
    }

    @objc private func showLastError() {
        guard let e = status.lastError else { return }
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
        actions.reloadConfig()
    }

    @objc private func restartWhisper() {
        actions.restartWhisper()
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

    @objc private func openMicSettings() { Permissions.openMicrophoneSettings() }
    @objc private func openInputMonitoring() { Permissions.openInputMonitoringSettings() }
    @objc private func openAccessibility() { Permissions.openAccessibilitySettings() }
    @objc private func openKeyboardSettings() { Permissions.openKeyboardSettings() }
}

private extension String {
    /// «через 10 мин» → «Через 10 мин».
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
