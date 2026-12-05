import Cocoa
import OSLog
import VoiceInputNextCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let logger = Logger(subsystem: "com.voiceinputnext.app", category: "App")

    private let settings: AppSettings
    private let speechEngine: any SpeechEngine = AppleSpeechAnalyzerEngine()
    private let postProcessor: any TextPostProcessor = DefaultTextPostProcessor()
    private let historyStore: HistoryStore
    private let hotkeyListener = HotkeyListener()
    private let permissionManager = PermissionManager()
    private let textInjector = TextInjector()
    private let audioMuter = SystemAudioMuter()
    private let soundFeedback = SoundFeedback()
    private let capsule = CapsuleWindowController()

    private var stateMachine = HotkeyStateMachine(holdThreshold: 0.35)
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()
    private var eventTapActive = false

    // Recording session lifecycle guards
    private var sessionToken: UInt64 = 0
    private var activeStartTask: Task<(any SpeechRecognitionSession)?, Never>?
    private var activeSession: (any SpeechRecognitionSession)?
    private var hasReceivedSpeechText = false
    private var currentDictionary: PersonalDictionary = .empty

    override init() {
        let settings = AppSettings()
        self.settings = settings
        self.historyStore = HistoryStore(maxEntries: 10, loadExisting: settings.saveHistoryEnabled)
        super.init()
    }

    // MARK: - App Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        currentDictionary = PersonalDictionary.loadOrCreate()
        setupStatusBar()
        wireHotkeys()
        permissionManager.requestStartupPermissions(
            tryStartHotkey: { [weak self] in
                self?.ensureHotkeyListenerStarted() ?? false
            },
            onStateChanged: { [weak self] in
                self?.refreshPermissionUI()
            }
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        audioMuter.restoreImmediately()
        hotkeyListener.stop()
        if let session = activeSession {
            Task { await session.cancel() }
        }
    }

    @objc private func handleAppDidBecomeActive() {
        _ = ensureHotkeyListenerStarted()
        refreshPermissionUI()
    }

    func menuWillOpen(_ menu: NSMenu) {
        _ = ensureHotkeyListenerStarted()
        rebuildMenu()
        updateStatusIcon()
    }

    // MARK: - Hotkey Wiring

    private func wireHotkeys() {
        hotkeyListener.shouldConsumeEscape = { [weak self] in
            MainActor.assumeIsolated {
                self?.stateMachine.isActive ?? false
            }
        }

        hotkeyListener.onFnDown = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                let action = self.stateMachine.handleFnDown(at: ProcessInfo.processInfo.systemUptime)
                self.performHotkeyAction(action)
            }
        }

        hotkeyListener.onFnUp = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                let action = self.stateMachine.handleFnUp(at: ProcessInfo.processInfo.systemUptime)
                self.performHotkeyAction(action)
            }
        }

        hotkeyListener.onEscape = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                let action = self.stateMachine.handleEscape()
                self.performHotkeyAction(action)
            }
        }

        hotkeyListener.onOtherKeyWhileFnHeld = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                let action = self.stateMachine.handleOtherKeyDown()
                self.performHotkeyAction(action)
            }
        }

        hotkeyListener.onAvailabilityChanged = { [weak self] available in
            DispatchQueue.main.async {
                guard let self else { return }
                self.eventTapActive = available
                self.refreshPermissionUI()
            }
        }
    }

    private func performHotkeyAction(_ action: HotkeyStateMachine.Action) {
        switch action {
        case .none:
            break
        case .startRecording:
            beginRecording()
        case .lockHandsFree:
            capsule.setMode(.handsFree)
            if !hasReceivedSpeechText {
                capsule.updateText("长录中 · 按 Fn 结束 · Esc 取消", isPlaceholder: true)
            }
            updateStatusIcon()
        case .finishRecording:
            finishRecording()
        case .cancelRecording(let silent):
            cancelRecording(silent: silent)
        }
    }

    // MARK: - Recording Orchestration

    private func beginRecording() {
        let ready = permissionManager.ensureRecordingPermissionsReady(
            eventTapActive: eventTapActive,
            tryStartHotkey: { [weak self] in
                self?.ensureHotkeyListenerStarted() ?? false
            },
            onStateChanged: { [weak self] in
                self?.refreshPermissionUI()
            }
        )
        guard ready else {
            stateMachine.handleSessionEnded()
            return
        }

        sessionToken &+= 1
        let myToken = sessionToken
        hasReceivedSpeechText = false
        currentDictionary = PersonalDictionary.loadOrCreate()

        if settings.soundFeedbackEnabled {
            soundFeedback.playStart()
        }
        if settings.muteMediaWhileRecording {
            // Brief 110ms delay lets the subtle start chime play before muting media.
            let delay: TimeInterval = settings.soundFeedbackEnabled ? 0.11 : 0.0
            audioMuter.muteForRecording(delay: delay)
        }

        capsule.show(placeholder: "松手结束 · 轻点长录 · Esc 取消", mode: .holdToTalk)
        updateStatusIcon()

        let options = RecognitionOptions(
            localeIdentifier: settings.language,
            variant: settings.engineVariant,
            contextualStrings: currentDictionary.allContextualStrings
        )

        activeStartTask = Task { [weak self] () -> (any SpeechRecognitionSession)? in
            guard let self else { return nil }
            do {
                let session = try await self.speechEngine.startLiveSession(
                    options: options,
                    onRMS: { [weak self] rms in
                        Task { @MainActor in
                            guard let self, self.sessionToken == myToken else { return }
                            self.capsule.updateRMSLevel(rms)
                        }
                    },
                    onUpdate: { [weak self] update in
                        Task { @MainActor in
                            guard let self, self.sessionToken == myToken else { return }
                            self.handleRecognitionUpdate(update)
                        }
                    }
                )

                guard self.sessionToken == myToken else {
                    await session.cancel()
                    return nil
                }
                self.activeSession = session
                return session
            } catch {
                guard self.sessionToken == myToken else { return nil }
                self.logger.error("start_failed error=\(error.localizedDescription, privacy: .public)")
                self.audioMuter.restoreImmediately()
                self.capsule.updateText("启动失败：\(error.localizedDescription)", isPlaceholder: false)
                self.stateMachine.handleSessionEnded()
                self.updateStatusIcon()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                    guard let self, self.sessionToken == myToken else { return }
                    self.capsule.dismiss()
                }
                return nil
            }
        }
    }

    private func handleRecognitionUpdate(_ update: RecognitionUpdate) {
        switch update {
        case .preparing:
            break
        case .downloadingAsset(let progress):
            capsule.updateText("正在下载系统语音模型 \(Int(progress * 100))%…", isPlaceholder: true)
        case .listening:
            if !hasReceivedSpeechText {
                let hint = stateMachine.isHandsFree
                    ? "长录中 · 按 Fn 结束 · Esc 取消"
                    : "松手结束 · 轻点长录 · Esc 取消"
                capsule.updateText(hint, isPlaceholder: true)
            }
        case .partial(let finalized, let volatile):
            let combined = finalized + volatile
            if !combined.isEmpty {
                hasReceivedSpeechText = true
                capsule.updateText(combined, isPlaceholder: false)
            }
        }
    }

    private func finishRecording() {
        let myToken = sessionToken
        let startTask = activeStartTask
        activeStartTask = nil

        capsule.setMode(.finalizing)
        if !hasReceivedSpeechText {
            capsule.updateText("识别中…", isPlaceholder: true)
        }
        updateStatusIcon()

        let dictionary = currentDictionary
        let postContext = PostProcessContext(
            localeIdentifier: settings.language,
            enablePausePunctuation: settings.pausePunctuationEnabled,
            pauseThresholdSeconds: settings.pauseThresholdSeconds,
            enablePanguSpacing: settings.panguSpacingEnabled,
            dictionary: dictionary
        )
        let locale = settings.language

        Task { [weak self] in
            guard let self else { return }
            let session: (any SpeechRecognitionSession)?
            if let existing = self.activeSession {
                session = existing
            } else {
                session = await startTask?.value
            }
            self.activeSession = nil

            self.audioMuter.restoreImmediately()

            guard self.sessionToken == myToken, let session else {
                self.capsule.dismiss()
                self.stateMachine.handleSessionEnded()
                self.updateStatusIcon()
                return
            }

            let startedFinalize = ContinuousClock.now
            do {
                let raw = try await session.finish()
                let finalText = try await self.postProcessor.process(raw, context: postContext)
                let elapsed = ContinuousClock.now - startedFinalize
                let ms = elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
                self.logger.notice("finalize_ok ms=\(ms, privacy: .public) chars=\(finalText.count, privacy: .public)")

                if self.settings.soundFeedbackEnabled {
                    self.soundFeedback.playStop()
                }
                self.capsule.dismiss()

                if !finalText.isEmpty {
                    if self.settings.saveHistoryEnabled {
                        self.historyStore.append(text: finalText, locale: locale)
                        self.rebuildMenu()
                    }
                    self.textInjector.inject(finalText)
                }
            } catch {
                self.logger.error("finalize_failed error=\(error.localizedDescription, privacy: .public)")
                self.capsule.dismiss()
            }

            self.stateMachine.handleSessionEnded()
            self.updateStatusIcon()
        }
    }

    private func cancelRecording(silent: Bool) {
        sessionToken &+= 1
        let startTask = activeStartTask
        activeStartTask = nil
        let existing = activeSession
        activeSession = nil

        audioMuter.restoreImmediately()
        if !silent && settings.soundFeedbackEnabled {
            soundFeedback.playCancel()
        }
        capsule.dismiss()
        updateStatusIcon()

        Task {
            if let existing {
                await existing.cancel()
            } else if let started = await startTask?.value {
                await started.cancel()
            }
        }
    }

    // MARK: - Status Bar & Menu

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusMenu.delegate = self
        statusItem.menu = statusMenu
        updateStatusIcon()
        rebuildMenu()
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let permissions = permissionManager.snapshot(eventTapActive: eventTapActive)
        let symbolName: String
        switch stateMachine.state {
        case .pressingFromIdle:
            symbolName = "mic.fill"
        case .handsFreeLocked:
            symbolName = "waveform.circle.fill"
        case .finishing:
            symbolName = "ellipsis.circle"
        case .idle, .suppressedUntilFnUp:
            symbolName = permissions.allGranted ? "waveform" : "exclamationmark.triangle"
        }
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "VoiceInputNext")
        image?.isTemplate = true
        button.image = image
    }

    private func rebuildMenu() {
        let menu = statusMenu
        menu.removeAllItems()

        let permissions = permissionManager.snapshot(eventTapActive: eventTapActive)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "dev"
        let header = NSMenuItem(title: "VoiceInputNext \(version) (\(build))", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let hint = NSMenuItem(title: "按住 Fn 说话 · 轻点长录 · Esc 取消", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)

        if !permissions.missingPermissions.isEmpty {
            menu.addItem(NSMenuItem.separator())
            for kind in permissions.missingPermissions {
                let grant = NSMenuItem(
                    title: "⚠️ 授予「\(kind.displayName)」权限（\(kind.shortRequirement)）",
                    action: #selector(handlePermissionMenuItem(_:)),
                    keyEquivalent: ""
                )
                grant.target = self
                grant.representedObject = kind
                menu.addItem(grant)
            }
        }

        menu.addItem(NSMenuItem.separator())

        // Recent history (quick copy)
        if settings.saveHistoryEnabled {
            if let latest = historyStore.latest {
                let preview = Self.truncatedPreview(latest.text, maxLength: 26)
                let copyLast = NSMenuItem(
                    title: "复制上一条：\(preview)",
                    action: #selector(copyHistoryEntry(_:)),
                    keyEquivalent: ""
                )
                copyLast.target = self
                copyLast.representedObject = latest.text
                menu.addItem(copyLast)
            }

            let historyMenuItem = NSMenuItem(title: "最近记录（最多 10 条）", action: nil, keyEquivalent: "")
            let historySubmenu = NSMenu()
            if historyStore.entries.isEmpty {
                let empty = NSMenuItem(title: "暂无记录", action: nil, keyEquivalent: "")
                empty.isEnabled = false
                historySubmenu.addItem(empty)
            } else {
                let formatter = DateFormatter()
                formatter.dateFormat = "HH:mm"
                for entry in historyStore.entries {
                    let time = formatter.string(from: entry.timestamp)
                    let title = "[\(time)] \(Self.truncatedPreview(entry.text, maxLength: 36))"
                    let item = NSMenuItem(title: title, action: #selector(copyHistoryEntry(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = entry.text
                    item.toolTip = entry.text
                    historySubmenu.addItem(item)
                }
                historySubmenu.addItem(NSMenuItem.separator())
                let clearItem = NSMenuItem(title: "清空历史", action: #selector(clearHistory), keyEquivalent: "")
                clearItem.target = self
                historySubmenu.addItem(clearItem)
            }
            historyMenuItem.submenu = historySubmenu
            menu.addItem(historyMenuItem)
        } else {
            let disabledItem = NSMenuItem(title: "最近记录（已关闭本地保存）", action: nil, keyEquivalent: "")
            disabledItem.isEnabled = false
            menu.addItem(disabledItem)
        }

        menu.addItem(NSMenuItem.separator())

        // Language
        let langItem = NSMenuItem(title: "识别语言", action: nil, keyEquivalent: "")
        let langMenu = NSMenu()
        for lang in AppSettings.supportedLanguages {
            let item = NSMenuItem(title: lang.name, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = lang.code
            item.state = (lang.code == settings.language) ? .on : .off
            langMenu.addItem(item)
        }
        langItem.submenu = langMenu
        menu.addItem(langItem)

        // Engine variant
        let engineItem = NSMenuItem(title: "原生引擎", action: nil, keyEquivalent: "")
        let engineMenu = NSMenu()
        for variant in AppleEngineVariant.allCases {
            let item = NSMenuItem(title: variant.displayName, action: #selector(selectEngine(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = variant.rawValue
            item.state = (variant == settings.engineVariant) ? .on : .off
            engineMenu.addItem(item)
        }
        engineItem.submenu = engineMenu
        menu.addItem(engineItem)

        // Pause punctuation submenu
        let pauseSummary: String
        if settings.pausePunctuationEnabled {
            pauseSummary = String(format: "停顿自动断句（%.2fs）", settings.pauseThresholdSeconds)
        } else {
            pauseSummary = "停顿自动断句（已关闭）"
        }
        let pauseItem = NSMenuItem(title: pauseSummary, action: nil, keyEquivalent: "")
        let pauseMenu = NSMenu()

        let pauseOffItem = NSMenuItem(title: "关闭", action: #selector(disablePausePunctuation), keyEquivalent: "")
        pauseOffItem.target = self
        pauseOffItem.state = settings.pausePunctuationEnabled ? .off : .on
        pauseMenu.addItem(pauseOffItem)
        pauseMenu.addItem(NSMenuItem.separator())

        for preset in AppSettings.pauseThresholdPresets {
            let item = NSMenuItem(
                title: preset.label,
                action: #selector(selectPauseThreshold(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = preset.seconds
            let isSelected = settings.pausePunctuationEnabled
                && abs(settings.pauseThresholdSeconds - preset.seconds) < 0.01
            item.state = isSelected ? .on : .off
            pauseMenu.addItem(item)
        }
        pauseItem.submenu = pauseMenu
        menu.addItem(pauseItem)

        menu.addItem(NSMenuItem.separator())

        // Toggles
        menu.addItem(makeToggleItem(
            title: "中英文间自动加空格",
            isOn: settings.panguSpacingEnabled,
            action: #selector(togglePanguSpacing)
        ))
        menu.addItem(makeToggleItem(
            title: "开始/结束轻提示音",
            isOn: settings.soundFeedbackEnabled,
            action: #selector(toggleSoundFeedback)
        ))
        menu.addItem(makeToggleItem(
            title: "录音时自动静音媒体",
            isOn: settings.muteMediaWhileRecording,
            action: #selector(toggleMuteMedia)
        ))
        menu.addItem(makeToggleItem(
            title: "保存最近 10 条历史（本地）",
            isOn: settings.saveHistoryEnabled,
            action: #selector(toggleSaveHistory)
        ))

        let dictItem = NSMenuItem(title: "编辑个人词典 (dictionary.json)…", action: #selector(openDictionaryFile), keyEquivalent: "")
        dictItem.target = self
        menu.addItem(dictItem)

        // Permissions status submenu
        let permItem = NSMenuItem(
            title: permissions.allGranted ? "权限状态（全部就绪）" : "权限状态（缺少 \(permissions.missingPermissions.count) 项）",
            action: nil,
            keyEquivalent: ""
        )
        let permMenu = NSMenu()
        for kind in PermissionKind.allCases {
            let state = permissions.state(for: kind)
            let item = NSMenuItem(
                title: "\(kind.displayName)：\(state.badge)",
                action: state.isAuthorized ? nil : #selector(handlePermissionMenuItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = kind
            item.isEnabled = !state.isAuthorized
            permMenu.addItem(item)
        }
        permMenu.addItem(NSMenuItem.separator())
        let recheckItem = NSMenuItem(title: "重新检查权限", action: #selector(recheckPermissions), keyEquivalent: "")
        recheckItem.target = self
        permMenu.addItem(recheckItem)
        permItem.submenu = permMenu
        menu.addItem(permItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 VoiceInputNext", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)
    }

    private func makeToggleItem(title: String, isOn: Bool, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = isOn ? .on : .off
        return item
    }

    private static func truncatedPreview(_ text: String, maxLength: Int) -> String {
        let singleLine = text.replacingOccurrences(of: "\n", with: " ")
        guard singleLine.count > maxLength else { return singleLine }
        return String(singleLine.prefix(maxLength)) + "…"
    }

    // MARK: - Menu Actions

    @objc private func copyHistoryEntry(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    @objc private func clearHistory() {
        historyStore.clear()
        rebuildMenu()
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        settings.language = code
        rebuildMenu()
    }

    @objc private func selectEngine(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let variant = AppleEngineVariant(rawValue: raw) else { return }
        settings.engineVariant = variant
        rebuildMenu()
    }

    @objc private func disablePausePunctuation() {
        settings.pausePunctuationEnabled = false
        rebuildMenu()
    }

    @objc private func selectPauseThreshold(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? Double else { return }
        settings.pausePunctuationEnabled = true
        settings.pauseThresholdSeconds = seconds
        rebuildMenu()
    }

    @objc private func togglePanguSpacing() {
        settings.panguSpacingEnabled.toggle()
        rebuildMenu()
    }

    @objc private func toggleSoundFeedback() {
        settings.soundFeedbackEnabled.toggle()
        rebuildMenu()
    }

    @objc private func toggleMuteMedia() {
        settings.muteMediaWhileRecording.toggle()
        if !settings.muteMediaWhileRecording {
            audioMuter.restoreImmediately()
        }
        rebuildMenu()
    }

    @objc private func toggleSaveHistory() {
        settings.saveHistoryEnabled.toggle()
        if !settings.saveHistoryEnabled {
            historyStore.purgeFromDisk()
        }
        rebuildMenu()
    }

    @objc private func openDictionaryFile() {
        let url = PersonalDictionary.defaultURL()
        _ = PersonalDictionary.loadOrCreate(at: url)
        NSWorkspace.shared.open(url)
    }

    @objc private func handlePermissionMenuItem(_ sender: NSMenuItem) {
        guard let kind = sender.representedObject as? PermissionKind else { return }
        permissionManager.promptForPermission(
            kind,
            eventTapActive: eventTapActive,
            tryStartHotkey: { [weak self] in
                self?.ensureHotkeyListenerStarted() ?? false
            },
            onStateChanged: { [weak self] in
                self?.refreshPermissionUI()
            }
        )
    }

    @objc private func recheckPermissions() {
        _ = ensureHotkeyListenerStarted()
        refreshPermissionUI()
    }

    // MARK: - Permissions & Hotkey Helpers

    @discardableResult
    private func ensureHotkeyListenerStarted() -> Bool {
        if hotkeyListener.isActive {
            eventTapActive = true
            return true
        }
        let ok = hotkeyListener.start()
        eventTapActive = ok
        return ok
    }

    private func refreshPermissionUI() {
        updateStatusIcon()
        rebuildMenu()
    }
}
