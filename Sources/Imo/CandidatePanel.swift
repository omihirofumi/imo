import AppKit

@MainActor
public final class CandidatePanel {
    private let panel: NSPanel
    private let stackView: NSStackView
    private let visualEffectView: NSVisualEffectView

    private static let maxVisibleCount = 9
    private static let panelWidth: CGFloat = 260
    private static let rowHeight: CGFloat = 26
    private static let horizontalPadding: CGFloat = 6
    private static let verticalPadding: CGFloat = 6

    public init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isFloatingPanel = true

        let visualEffect = NSVisualEffectView(frame: panel.contentRect(forFrameRect: panel.frame))
        visualEffect.material = .popover
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = 8
        visualEffect.layer?.masksToBounds = true
        visualEffect.layer?.borderWidth = 0.5
        visualEffect.layer?.borderColor = NSColor.separatorColor.cgColor

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false

        visualEffect.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: Self.horizontalPadding),
            stack.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -Self.horizontalPadding),
            stack.topAnchor.constraint(equalTo: visualEffect.topAnchor, constant: Self.verticalPadding),
            stack.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor, constant: -Self.verticalPadding),
        ])

        panel.contentView = visualEffect
        self.panel = panel
        self.visualEffectView = visualEffect
        self.stackView = stack
    }

    public var isVisible: Bool {
        panel.isVisible
    }

    public func update(
        candidates: [String],
        selectedIndex: Int,
        anchorRect: NSRect,
        clientWindowLevel: CGWindowLevel
    ) {
        guard !candidates.isEmpty else {
            hide()
            return
        }

        let clampedIndex = max(0, min(selectedIndex, candidates.count - 1))
        let pageStart = (clampedIndex / Self.maxVisibleCount) * Self.maxVisibleCount
        let pageEnd = min(pageStart + Self.maxVisibleCount, candidates.count)
        let visibleSlice = Array(candidates[pageStart..<pageEnd])

        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        var maxTextWidth: CGFloat = 140
        let font = NSFont.systemFont(ofSize: 14)

        for (offset, candidate) in visibleSlice.enumerated() {
            let absoluteIndex = pageStart + offset
            let isSelected = absoluteIndex == clampedIndex
            let measured = (candidate as NSString).size(withAttributes: [.font: font]).width
            maxTextWidth = max(maxTextWidth, measured + 68)

            let row = CandidateRowView(
                indexText: "\(offset + 1)",
                candidateText: candidate,
                isSelected: isSelected,
                font: font
            )
            row.translatesAutoresizingMaskIntoConstraints = false
            stackView.addArrangedSubview(row)
            NSLayoutConstraint.activate([
                row.widthAnchor.constraint(equalTo: stackView.widthAnchor),
                row.heightAnchor.constraint(equalToConstant: Self.rowHeight),
            ])
        }

        let footer = NSTextField(labelWithString: "\(clampedIndex + 1) / \(candidates.count)")
        footer.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        footer.textColor = .secondaryLabelColor
        footer.alignment = .right
        footer.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(footer)
        NSLayoutConstraint.activate([
            footer.widthAnchor.constraint(equalTo: stackView.widthAnchor),
        ])

        let width = min(max(maxTextWidth, 160), 440)
        let height = CGFloat(visibleSlice.count) * Self.rowHeight
            + CGFloat(visibleSlice.count) * stackView.spacing
            + 16
            + Self.verticalPadding * 2

        let levelRaw = max(
            Int(clientWindowLevel) + 1,
            Int(CGWindowLevelForKey(.popUpMenuWindow))
        )
        panel.level = NSWindow.Level(rawValue: levelRaw)

        let origin = calculateOrigin(anchorRect: anchorRect, panelSize: NSSize(width: width, height: height))
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
        panel.orderFrontRegardless()
    }

    public func hide() {
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func calculateOrigin(anchorRect: NSRect, panelSize: NSSize) -> NSPoint {
        let gap: CGFloat = 4
        let isValidAnchor = !anchorRect.isNull
            && !anchorRect.isInfinite
            && anchorRect.origin.x.isFinite
            && anchorRect.origin.y.isFinite
            && anchorRect.size.width.isFinite
            && anchorRect.size.height.isFinite
        let standardized = isValidAnchor ? anchorRect.standardized : .zero
        let effectiveAnchor: NSRect
        let screen: NSScreen?

        if !isValidAnchor || standardized == .zero {
            let mouse = NSEvent.mouseLocation
            screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
                ?? NSScreen.main
                ?? NSScreen.screens.first
            effectiveAnchor = NSRect(x: mouse.x, y: mouse.y, width: 1, height: 1)
        } else {
            let probeRect = NSRect(
                x: standardized.minX,
                y: standardized.minY,
                width: max(standardized.width, 1),
                height: max(standardized.height, 1)
            )
            screen = NSScreen.screens.first { $0.frame.intersects(probeRect) }
                ?? NSScreen.main
                ?? NSScreen.screens.first
            effectiveAnchor = standardized
        }

        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var x = effectiveAnchor.minX
        if x + panelSize.width > visibleFrame.maxX {
            x = visibleFrame.maxX - panelSize.width
        }
        if x < visibleFrame.minX {
            x = visibleFrame.minX
        }

        var y = effectiveAnchor.minY - panelSize.height - gap
        if y < visibleFrame.minY {
            y = effectiveAnchor.maxY + gap
        }
        if y < visibleFrame.minY {
            y = visibleFrame.minY
        }
        if y + panelSize.height > visibleFrame.maxY {
            y = max(visibleFrame.minY, visibleFrame.maxY - panelSize.height)
        }

        return NSPoint(x: x, y: y)
    }
}

private final class CandidateRowView: NSView {
    init(indexText: String, candidateText: String, isSelected: Bool, font: NSFont) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5
        if isSelected {
            layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        }

        let indexLabel = NSTextField(labelWithString: indexText)
        indexLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        indexLabel.textColor = isSelected ? NSColor.white.withAlphaComponent(0.85) : .tertiaryLabelColor
        indexLabel.alignment = .center
        indexLabel.translatesAutoresizingMaskIntoConstraints = false

        let textLabel = NSTextField(labelWithString: candidateText)
        textLabel.font = font
        textLabel.textColor = isSelected ? .white : .labelColor
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(indexLabel)
        addSubview(textLabel)

        NSLayoutConstraint.activate([
            indexLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            indexLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            indexLabel.widthAnchor.constraint(equalToConstant: 16),

            textLabel.leadingAnchor.constraint(equalTo: indexLabel.trailingAnchor, constant: 4),
            textLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            textLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
