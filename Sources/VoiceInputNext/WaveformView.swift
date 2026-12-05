import Cocoa

@MainActor
final class WaveformView: NSView {
    private static let barCount = 5
    private static let barWeights: [CGFloat] = [0.5, 0.82, 1.0, 0.78, 0.55]
    private static let attackRate: CGFloat = 0.42
    private static let releaseRate: CGFloat = 0.16
    private static let jitterAmount: CGFloat = 0.04

    private var smoothedLevels: [CGFloat] = Array(repeating: 0, count: barCount)
    private var targetRMS: CGFloat = 0
    private let barSpacing: CGFloat = 3
    private let minBarHeight: CGFloat = 4

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateRMS(_ level: Float) {
        targetRMS = CGFloat(max(0, min(1, level)))
    }

    func tick() {
        for i in 0..<Self.barCount {
            let target = targetRMS * Self.barWeights[i]
            let jitter = CGFloat.random(in: -Self.jitterAmount...Self.jitterAmount)
            let desired = max(0, min(1, target + jitter))
            let current = smoothedLevels[i]
            let rate = desired > current ? Self.attackRate : Self.releaseRate
            smoothedLevels[i] = current + (desired - current) * rate
        }
        needsDisplay = true
    }

    func resetLevels() {
        smoothedLevels = Array(repeating: 0, count: Self.barCount)
        targetRMS = 0
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let count = CGFloat(Self.barCount)
        let totalSpacing = barSpacing * (count - 1)
        let barWidth = (bounds.width - totalSpacing) / count
        let maxBarHeight = bounds.height

        for i in 0..<Self.barCount {
            let level = smoothedLevels[i]
            let barHeight = max(minBarHeight, level * maxBarHeight)
            let x = CGFloat(i) * (barWidth + barSpacing)
            let y = (bounds.height - barHeight) / 2

            let rect = NSRect(x: x, y: y, width: barWidth, height: barHeight)
            let path = NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2)
            let alpha = 0.55 + level * 0.45
            ctx.setFillColor(NSColor.white.withAlphaComponent(alpha).cgColor)
            path.fill()
        }
    }
}
