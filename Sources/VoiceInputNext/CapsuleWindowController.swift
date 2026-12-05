import Cocoa

@MainActor
final class CapsuleWindowController {
    private var panel: NSPanel?
    private var contentView: CapsuleContentView?
    private var animationTimer: Timer?
    private var isShowing = false

    func show(placeholder: String, mode: CapsuleContentView.Mode = .holdToTalk) {
        if panel == nil {
            createPanel()
        }
        guard let panel, let contentView else { return }

        contentView.reset()
        contentView.setMode(mode)
        contentView.setText(placeholder, isPlaceholder: true)

        let screenFrame = activeScreenVisibleFrame()
        let width = contentView.idealWidth
        let x = screenFrame.midX - width / 2
        let y = screenFrame.minY + 60
        panel.setFrame(
            NSRect(x: x, y: y, width: width, height: CapsuleContentView.capsuleHeight),
            display: false
        )

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        isShowing = true

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ctx.allowsImplicitAnimation = true
            panel.animator().alphaValue = 1
        }

        startAnimationTimer()
    }

    func setMode(_ mode: CapsuleContentView.Mode) {
        contentView?.setMode(mode)
    }

    func updateText(_ text: String, isPlaceholder: Bool = false) {
        guard let contentView, let panel, isShowing else { return }
        contentView.setText(text, isPlaceholder: isPlaceholder)

        let newWidth = contentView.idealWidth
        let screenFrame = activeScreenVisibleFrame()
        let x = screenFrame.midX - newWidth / 2
        let y = panel.frame.origin.y
        panel.setFrame(
            NSRect(x: x, y: y, width: newWidth, height: CapsuleContentView.capsuleHeight),
            display: true
        )
    }

    func updateRMSLevel(_ level: Float) {
        contentView?.updateRMS(level)
    }

    func dismiss() {
        guard let panel, isShowing else { return }
        isShowing = false
        stopAnimationTimer()

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            ctx.allowsImplicitAnimation = true
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isShowing else { return }
                panel.orderOut(nil)
                self.contentView?.reset()
            }
        })
    }

    private func createPanel() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: CapsuleContentView.capsuleHeight),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false

        let content = CapsuleContentView(
            frame: NSRect(x: 0, y: 0, width: 280, height: CapsuleContentView.capsuleHeight)
        )
        panel.contentView = content

        self.panel = panel
        self.contentView = content
    }

    private func activeScreenVisibleFrame() -> NSRect {
        let mouseLocation = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
            return screen.visibleFrame
        }
        return NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    }

    private func startAnimationTimer() {
        stopAnimationTimer()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.contentView?.tickAnimation()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func stopAnimationTimer() {
        animationTimer?.invalidate()
        animationTimer = nil
    }
}
