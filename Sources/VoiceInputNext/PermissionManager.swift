import ApplicationServices
import AVFoundation
import Cocoa
import Speech

enum PermissionKind: CaseIterable {
    case accessibility
    case microphone
    case speechRecognition

    var displayName: String {
        switch self {
        case .accessibility: return "辅助功能"
        case .microphone: return "麦克风"
        case .speechRecognition: return "语音识别"
        }
    }

    var shortRequirement: String {
        switch self {
        case .accessibility: return "监听全局 Fn 键并自动上屏"
        case .microphone: return "采集本地语音输入"
        case .speechRecognition: return "调用系统离线语音引擎"
        }
    }

    var settingsURL: URL? {
        switch self {
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        case .microphone:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        case .speechRecognition:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
        }
    }
}

enum PermissionState: Equatable {
    case authorized
    case notDetermined
    case denied
    case restricted

    var isAuthorized: Bool { self == .authorized }

    var badge: String {
        switch self {
        case .authorized: return "✅ 已授权"
        case .notDetermined: return "⚠️ 未授权"
        case .denied: return "⚠️ 已拒绝"
        case .restricted: return "⛔ 受系统限制"
        }
    }
}

struct PermissionSnapshot: Equatable {
    let accessibility: PermissionState
    let microphone: PermissionState
    let speechRecognition: PermissionState

    var allGranted: Bool {
        accessibility.isAuthorized && microphone.isAuthorized && speechRecognition.isAuthorized
    }

    var missingPermissions: [PermissionKind] {
        var missing: [PermissionKind] = []
        if !accessibility.isAuthorized { missing.append(.accessibility) }
        if !microphone.isAuthorized { missing.append(.microphone) }
        if !speechRecognition.isAuthorized { missing.append(.speechRecognition) }
        return missing
    }

    func state(for kind: PermissionKind) -> PermissionState {
        switch kind {
        case .accessibility: return accessibility
        case .microphone: return microphone
        case .speechRecognition: return speechRecognition
        }
    }
}

@MainActor
final class PermissionManager {
    private var hasShownStartupAccessibilityAlert = false
    private var pollTask: Task<Void, Never>?

    deinit {
        pollTask?.cancel()
    }

    func snapshot(eventTapActive: Bool) -> PermissionSnapshot {
        PermissionSnapshot(
            accessibility: (eventTapActive || AXIsProcessTrusted()) ? .authorized : .denied,
            microphone: mapAudioStatus(AVCaptureDevice.authorizationStatus(for: .audio)),
            speechRecognition: mapSpeechStatus(SFSpeechRecognizer.authorizationStatus())
        )
    }

    /// Runs initial permission checks sequentially so system sheets never stack on top of each other.
    func requestStartupPermissions(
        tryStartHotkey: @escaping @MainActor () -> Bool,
        onStateChanged: @escaping @MainActor () -> Void
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }

            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                onStateChanged()
            }

            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                _ = await Self.requestSpeechAuthorizationNonisolated()
                onStateChanged()
            }

            let hotkeyOK = tryStartHotkey()
            onStateChanged()

            if !hotkeyOK && !self.hasShownStartupAccessibilityAlert {
                self.hasShownStartupAccessibilityAlert = true
                self.promptForPermission(
                    .accessibility,
                    eventTapActive: false,
                    tryStartHotkey: tryStartHotkey,
                    onStateChanged: onStateChanged
                )
            }
        }
    }

    /// Ensures microphone and speech recognition are authorized before starting a recording session.
    func ensureRecordingPermissionsReady(
        eventTapActive: Bool,
        tryStartHotkey: @escaping @MainActor () -> Bool,
        onStateChanged: @escaping @MainActor () -> Void
    ) -> Bool {
        let current = snapshot(eventTapActive: eventTapActive)
        if !current.microphone.isAuthorized {
            promptForPermission(
                .microphone,
                eventTapActive: eventTapActive,
                tryStartHotkey: tryStartHotkey,
                onStateChanged: onStateChanged
            )
            return false
        }
        if !current.speechRecognition.isAuthorized {
            promptForPermission(
                .speechRecognition,
                eventTapActive: eventTapActive,
                tryStartHotkey: tryStartHotkey,
                onStateChanged: onStateChanged
            )
            return false
        }
        return true
    }

    func promptForPermission(
        _ kind: PermissionKind,
        eventTapActive: Bool,
        tryStartHotkey: @escaping @MainActor () -> Bool,
        onStateChanged: @escaping @MainActor () -> Void
    ) {
        let state = snapshot(eventTapActive: eventTapActive).state(for: kind)
        guard !state.isAuthorized else { return }

        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .informational

        switch kind {
        case .accessibility:
            alert.messageText = "需要「辅助功能」权限"
            alert.informativeText = """
            VoiceInputNext 需要辅助功能权限以全局监听 Fn 键，并将识别结果自动输入到当前光标位置（所有处理均在本地完成）。

            点击「打开系统设置」后，请在「隐私与安全性 → 辅助功能」中打开 VoiceInputNext 的开关，开启后将自动生效，无需重启。
            """
            alert.addButton(withTitle: "打开系统设置")
            alert.addButton(withTitle: "稍后")
            if alert.runModal() == .alertFirstButtonReturn {
                openSystemSettings(for: .accessibility, tryStartHotkey: tryStartHotkey, onStateChanged: onStateChanged)
            }

        case .microphone:
            alert.messageText = "需要「麦克风」权限"
            switch state {
            case .notDetermined:
                alert.informativeText = "VoiceInputNext 仅在你按下 Fn 说话时采集麦克风音频，全程在本地离线识别，不保存录音、不上传云端。"
                alert.addButton(withTitle: "立即授权")
                alert.addButton(withTitle: "取消")
                if alert.runModal() == .alertFirstButtonReturn {
                    Task { @MainActor in
                        _ = await AVCaptureDevice.requestAccess(for: .audio)
                        onStateChanged()
                    }
                }
            case .denied:
                alert.informativeText = """
                你之前拒绝了麦克风访问权限，导致无法采集语音。

                请在「系统设置 → 隐私与安全性 → 麦克风」中打开 VoiceInputNext 的开关（若系统提示重新打开应用，请按提示重启）。
                """
                alert.addButton(withTitle: "打开系统设置")
                alert.addButton(withTitle: "取消")
                if alert.runModal() == .alertFirstButtonReturn {
                    openSystemSettings(for: .microphone, tryStartHotkey: tryStartHotkey, onStateChanged: onStateChanged)
                }
            case .restricted:
                alert.informativeText = "当前设备的系统策略或家长控制限制了麦克风访问，请在系统设置中解除限制后再试。"
                alert.addButton(withTitle: "打开系统设置")
                alert.addButton(withTitle: "知道了")
                if alert.runModal() == .alertFirstButtonReturn {
                    openSystemSettings(for: .microphone, tryStartHotkey: tryStartHotkey, onStateChanged: onStateChanged)
                }
            case .authorized:
                break
            }

        case .speechRecognition:
            alert.messageText = "需要「语音识别」权限"
            switch state {
            case .notDetermined:
                alert.informativeText = "VoiceInputNext 使用苹果原生离线语音引擎（SpeechAnalyzer）在本机完成转写，不上传任何语音数据。"
                alert.addButton(withTitle: "立即授权")
                alert.addButton(withTitle: "取消")
                if alert.runModal() == .alertFirstButtonReturn {
                    Task { @MainActor in
                        _ = await Self.requestSpeechAuthorizationNonisolated()
                        onStateChanged()
                    }
                }
            case .denied:
                alert.informativeText = """
                你之前拒绝了语音识别权限，导致无法启动本地语音转写。

                请在「系统设置 → 隐私与安全性 → 语音识别」中打开 VoiceInputNext 的开关（若系统提示重新打开应用，请按提示重启）。
                """
                alert.addButton(withTitle: "打开系统设置")
                alert.addButton(withTitle: "取消")
                if alert.runModal() == .alertFirstButtonReturn {
                    openSystemSettings(for: .speechRecognition, tryStartHotkey: tryStartHotkey, onStateChanged: onStateChanged)
                }
            case .restricted:
                alert.informativeText = "当前设备的系统策略限制了语音识别功能，请在系统设置中检查限制选项。"
                alert.addButton(withTitle: "打开系统设置")
                alert.addButton(withTitle: "知道了")
                if alert.runModal() == .alertFirstButtonReturn {
                    openSystemSettings(for: .speechRecognition, tryStartHotkey: tryStartHotkey, onStateChanged: onStateChanged)
                }
            case .authorized:
                break
            }
        }
    }

    func openSystemSettings(
        for kind: PermissionKind,
        tryStartHotkey: @escaping @MainActor () -> Bool,
        onStateChanged: @escaping @MainActor () -> Void
    ) {
        if kind == .accessibility {
            // Triggers macOS to register this app bundle into the Accessibility list automatically.
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        if let url = kind.settingsURL {
            NSWorkspace.shared.open(url)
        }
        startPolling(tryStartHotkey: tryStartHotkey, onStateChanged: onStateChanged)
    }

    func startPolling(
        tryStartHotkey: @escaping @MainActor () -> Bool,
        onStateChanged: @escaping @MainActor () -> Void
    ) {
        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            var lastSnapshot: PermissionSnapshot?
            for _ in 0..<30 {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                let hotkeyOK = tryStartHotkey()
                let current = self.snapshot(eventTapActive: hotkeyOK)
                if current != lastSnapshot {
                    lastSnapshot = current
                    onStateChanged()
                }
                if current.allGranted {
                    return
                }
            }
        }
    }

    // MARK: - Helpers

    /// Invokes `SFSpeechRecognizer.requestAuthorization` outside `@MainActor` so Swift 6
    /// does not insert a main-queue isolation assertion when TCC replies on a background queue.
    private nonisolated static func requestSpeechAuthorizationNonisolated() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private func mapAudioStatus(_ status: AVAuthorizationStatus) -> PermissionState {
        switch status {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private func mapSpeechStatus(_ status: SFSpeechRecognizerAuthorizationStatus) -> PermissionState {
        switch status {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }
}
