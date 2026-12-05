import Cocoa

@MainActor
final class CapsuleContentView: NSView {
    enum Mode {
        case holdToTalk
        case handsFree
        case finalizing
    }

    static let capsuleHeight: CGFloat = 52
    private static let cornerRadius: CGFloat = 26
    private static let padding: CGFloat = 16
    private static let waveformSize = CGSize(width: 38, height: 26)
    private static let dotSize: CGFloat = 8
    private static let minTextWidth: CGFloat = 180
    private static let maxTextWidth: CGFloat = 460

    private let effectView = NSVisualEffectView()
    private let statusDot = NSView()
    private let waveformView = WaveformView()
    private let textLabel = NSTextField(labelWithString: "")

    private var fullText: String = ""
    private var isPlaceholder = true
    private var widthHighWater: CGFloat = 0

    var idealWidth: CGFloat {
        let textWidth = max(Self.minTextWidth, min(Self.maxTextWidth, measureTextWidth()))
        let chromeWidth = Self.padding + Self.dotSize + 10 + Self.waveformSize.width + 12 + textWidth + Self.padding
        if chromeWidth > widthHighWater {
            widthHighWater = chromeWidth
        }
        return widthHighWater
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)

        effectView.material = .hudWindow
        effectView.state = .active
        effectView.blendingMode = .behindWindow
        effectView.appearance = NSAppearance(named: .darkAqua)
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = Self.cornerRadius
        effectView.layer?.masksToBounds = true
        effectView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        effectView.layer?.borderWidth = 0.5
        effectView.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        effectView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effectView)

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = Self.dotSize / 2
        statusDot.layer?.backgroundColor = NSColor.systemRed.cgColor
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(statusDot)

        waveformView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(waveformView)

        textLabel.font = NSFont.systemFont(ofSize: 14.5, weight: .medium)
        textLabel.textColor = .white
        textLabel.lineBreakMode = .byTruncatingHead
        textLabel.maximumNumberOfLines = 1
        textLabel.cell?.truncatesLastVisibleLine = true
        textLabel.cell?.usesSingleLineMode = true
        textLabel.isBordered = false
        textLabel.drawsBackground = false
        textLabel.alignment = .left
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        textLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addSubview(textLabel)

        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),

            statusDot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.padding),
            statusDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusDot.widthAnchor.constraint(equalToConstant: Self.dotSize),
            statusDot.heightAnchor.constraint(equalToConstant: Self.dotSize),

            waveformView.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 10),
            waveformView.centerYAnchor.constraint(equalTo: centerYAnchor),
            waveformView.widthAnchor.constraint(equalToConstant: Self.waveformSize.width),
            waveformView.heightAnchor.constraint(equalToConstant: Self.waveformSize.height),

            textLabel.leadingAnchor.constraint(equalTo: waveformView.trailingAnchor, constant: 12),
            textLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.padding),
            textLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setMode(_ mode: Mode) {
        switch mode {
        case .holdToTalk:
            statusDot.layer?.backgroundColor = NSColor.systemRed.cgColor
        case .handsFree:
            statusDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
        case .finalizing:
            statusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        }
    }

    func setText(_ text: String, isPlaceholder: Bool = false) {
        self.fullText = text
        self.isPlaceholder = isPlaceholder
        textLabel.stringValue = text
        textLabel.textColor = isPlaceholder
            ? NSColor.white.withAlphaComponent(0.62)
            : NSColor.white
        textLabel.needsDisplay = true
    }

    func updateRMS(_ level: Float) {
        waveformView.updateRMS(level)
    }

    func tickAnimation() {
        waveformView.tick()
    }

    func reset() {
        fullText = ""
        isPlaceholder = true
        textLabel.stringValue = ""
        widthHighWater = 0
        waveformView.resetLevels()
    }

    private func measureTextWidth() -> CGFloat {
        guard !fullText.isEmpty else { return Self.minTextWidth }
        let attrs: [NSAttributedString.Key: Any] = [.font: textLabel.font ?? NSFont.systemFont(ofSize: 14.5)]
        let size = (fullText as NSString).size(withAttributes: attrs)
        return ceil(size.width) + 4
    }
}
