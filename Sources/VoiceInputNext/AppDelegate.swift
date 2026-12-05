import AVFoundation
import Cocoa
import OSLog
import Speech
import VoiceInputNextCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "com.voiceinputnext.app", category: "App")

    private let settings = AppSettings()
    private let speechEngine: any SpeechEngine = AppleSpeechAnalyzerEngine()
    private let postProcessor: any TextPostProcessor = DefaultTextPostProcessor()
    private let historyStore = HistoryStore(maxEntries: 10)
    private let hotkeyListener = HotkeyListener()
    private let textInjector = TextInjector()
    private let audioMuter = SystemAudioMuter()
    private let soundFeedback = SoundFeedback()
    private let capsule = CapsuleWindowController()

    private var stateMachine = HotkeyStateMachine(holdThreshold: 0.35)
    private var statusItem: NSStatusItem!
    private var accessibilityReady = false
    private var hasShownAccessibilityPrompt = false
    private var accessibilityPollTask: Task<Void, Never>?

    // Recording session lifecycle guards
    private var sessionToken: UInt64 = 0
    private var activeStartTask: Task<(any SpeechRecognitionSession)?, Never>?
    private var activeSession: (any SpeechRecognitionSession)?
    private var hasReceivedSpeechText = false
    private var currentDictionary: PersonalDictionary = .empty

    // MARK: - App Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        currentDictionary = PersonalDictionary.loadOrCreate()
        setupStatusBar()
        wireHotkeys()
        requestPermissions()
        refreshHotkeyListener(promptIfDenied: true)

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
        refreshHotkeyListener(promptIfDenied: false)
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
                self.accessibilityReady = available
                self.rebuildMenu()
                self.updateStatusIcon()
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
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        guard micStatus == .authorized else {
            stateMachine.handleSessionEnded()
            promptMicrophonePermission(status: micStatus)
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
            pauseThresholdSeconds: 0.55,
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
                    self.historyStore.append(text: finalText, locale: locale)
                    self.rebuildMenu()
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
        updateStatusIcon()
        rebuildMenu()
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let symbolName: String
        switch stateMachine.state {
        case .pressingFromIdle:
            symbolName = "mic.fill"
        case .handsFreeLocked:
            symbolName = "waveform.circle.fill"
        case .finishing:
            symbolName = "ellipsis.circle"
        case .idle, .suppressedUntilFnUp:
            symbolName = accessibilityReady ? "waveform" : "exclamationmark.triangle"
        }
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "VoiceInputNext")
        image?.isTemplate = true
        button.image = image
    }

    private func rebuildMenu() {
        let menu = NSMenu()

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "dev"
        let header = NSMenuItem(title: "VoiceInputNext \(version) (\(build))", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let hint = NSMenuItem(title: "按住 Fn 说话 · 轻点长录 · Esc 取消", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)

        if !accessibilityReady {
            menu.addItem(NSMenuItem.separator())
            let grant = NSMenuItem(
                title: "⚠️ 授予辅助功能权限（启用全局 Fn）",
                action: #selector(openAccessibilitySettings),
                keyEquivalent: ""
            )
            grant.target = self
            menu.addItem(grant)
        }

        menu.addItem(NSMenuItem.separator())

        // Recent history (quick copy)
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

        menu.addItem(NSMenuItem.separator())

        // Toggles
        menu.addItem(makeToggleItem(
            title: "停顿自动断句（时间戳）",
            isOn: settings.pausePunctuationEnabled,
            action: #selector(togglePausePunctuation)
        ))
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

        let dictItem = NSMenuItem(title: "编辑个人词典 (dictionary.json)…", action: #selector(openDictionaryFile), keyEquivalent: "")
        dictItem.target = self
        menu.addItem(dictItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 VoiceInputNext", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        statusItem.menu = menu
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

    @objc private func togglePausePunctuation() {
        settings.pausePunctuationEnabled.toggle()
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

    @objc private func openDictionaryFile() {
        let url = PersonalDictionary.defaultURL()
        _ = PersonalDictionary.loadOrCreate(at: url)
        NSWorkspace.shared.open(url)
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        scheduleAccessibilityPoll()
    }

    // MARK: - Permissions

    private func requestPermissions() {
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        Self.requestSpeechAuthorizationNonisolated()
    }

    /// Invokes `SFSpeechRecognizer.requestAuthorization` outside `@MainActor` so Swift 6
    /// does not insert a main-queue isolation assertion when TCC replies on a background queue.
    private nonisolated static func requestSpeechAuthorizationNonisolated() {
        SFSpeechRecognizer.requestAuthorization { _ in }
    }

    private func refreshHotkeyListener(promptIfDenied: Bool) {
        let ok = hotkeyListener.start()
        if !ok && promptIfDenied && !hasShownAccessibilityPrompt {
            hasShownAccessibilityPrompt = true
            let alert = NSAlert()
            alert.messageText = "需要辅助功能权限"
            alert.informativeText = "VoiceInputNext 需要辅助功能权限来全局监听 Fn 键并将识别结果自动输入到光标位置。请在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 VoiceInputNext。"
            alert.addButton(withTitle: "打开系统设置")
            alert.addButton(withTitle: "稍后")
            if alert.runModal() == .alertFirstButtonReturn {
                openAccessibilitySettings()
            }
        }
    }

    private func promptMicrophonePermission(status: AVAuthorizationStatus) {
        let alert = NSAlert()
        alert.messageText = "需要麦克风权限"
        if status == .notDetermined {
            alert.informativeText = "VoiceInputNext 需要访问麦克风才能进行本地语音识别。"
            alert.addButton(withTitle: "授权")
            alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn {
                Task {
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                }
            }
        } else {
            alert.informativeText = "请在「系统设置 → 隐私与安全性 → 麦克风」中允许 VoiceInputNext 访问麦克风。"
            alert.addButton(withTitle: "打开系统设置")
            alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func scheduleAccessibilityPoll() {
        accessibilityPollTask?.cancel()
        accessibilityPollTask = Task { @MainActor [weak self] in
            for _ in 0..<15 {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.refreshHotkeyListener(promptIfDenied: false)
                if self.accessibilityReady { return }
            }
        }
    }
}
