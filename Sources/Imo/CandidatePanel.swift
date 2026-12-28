import AppKit
import ImoCore

@MainActor
public final class CandidatePanel {
    private let panel: NSPanel
    private let stackView: NSStackView
    private let visualEffectView: NSVisualEffectView
    private var currentPanelSize = NSSize(width: CandidatePanel.panelWidth, height: 100)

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
        let pageStart = (clampedIndex / InputSessionEngine.candidatePageSize) * InputSessionEngine.candidatePageSize
        let pageEnd = min(pageStart + InputSessionEngine.candidatePageSize, candidates.count)
        let visibleSlice = Array(candidates[pageStart..<pageEnd])

        clearStack()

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

        presentPanel(size: NSSize(width: width, height: height), anchorRect: anchorRect, clientWindowLevel: clientWindowLevel)
    }

    public func updateRegistration(
        state: RegistrationDisplayState,
        anchorRect: NSRect,
        clientWindowLevel: CGWindowLevel
    ) {
        clearStack()

        let badgeLabel = NSTextField(labelWithString: "辞書登録")
        badgeLabel.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        badgeLabel.textColor = .white

        let badgeView = NSView()
        badgeView.wantsLayer = true
        badgeView.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        badgeView.layer?.cornerRadius = 4
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeView.addSubview(badgeLabel)
        NSLayoutConstraint.activate([
            badgeLabel.leadingAnchor.constraint(equalTo: badgeView.leadingAnchor, constant: 6),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: -6),
            badgeLabel.topAnchor.constraint(equalTo: badgeView.topAnchor, constant: 2),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeView.bottomAnchor, constant: -2),
        ])

        let readingText = "よみ: \(state.targetReading)"
        let readingFont = NSFont.systemFont(ofSize: 12, weight: .medium)
        let readingLabel = NSTextField(labelWithString: readingText)
        readingLabel.font = readingFont
        readingLabel.textColor = .labelColor
        readingLabel.lineBreakMode = .byTruncatingTail
        readingLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let headerRow = NSStackView(views: [badgeView, readingLabel])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(headerRow)
        NSLayoutConstraint.activate([
            headerRow.widthAnchor.constraint(equalTo: stackView.widthAnchor),
            headerRow.heightAnchor.constraint(equalToConstant: 20),
        ])

        let inputBox = RegistrationInputBoxView(
            committedWord: state.committedWord,
            subCandidate: state.subConversion.flatMap { sub -> String? in
                guard !sub.candidates.isEmpty else { return nil }
                let clamped = max(0, min(sub.selectedIndex, sub.candidates.count - 1))
                return sub.candidates[clamped]
            }
        )
        inputBox.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(inputBox)
        NSLayoutConstraint.activate([
            inputBox.widthAnchor.constraint(equalTo: stackView.widthAnchor),
            inputBox.heightAnchor.constraint(equalToConstant: 28),
        ])

        let previewString = state.committedWord + (state.subConversion.flatMap { sub -> String? in
            guard !sub.candidates.isEmpty else { return nil }
            let clamped = max(0, min(sub.selectedIndex, sub.candidates.count - 1))
            return sub.candidates[clamped]
        } ?? "")
        let inputFont = NSFont.systemFont(ofSize: 13)
        var maxWidth: CGFloat = 300
        let readingWidth = (readingText as NSString).size(withAttributes: [.font: readingFont]).width + 80
        let previewWidth = (previewString as NSString).size(withAttributes: [.font: inputFont]).width + 44
        maxWidth = max(maxWidth, readingWidth, previewWidth)

        var subRowsHeight: CGFloat = 0
        if let sub = state.subConversion, !sub.candidates.isEmpty {
            let clampedIndex = max(0, min(sub.selectedIndex, sub.candidates.count - 1))
            let pageStart = (clampedIndex / InputSessionEngine.candidatePageSize) * InputSessionEngine.candidatePageSize
            let pageEnd = min(pageStart + InputSessionEngine.candidatePageSize, sub.candidates.count)
            let visibleSlice = Array(sub.candidates[pageStart..<pageEnd])
            let font = NSFont.systemFont(ofSize: 14)

            for (offset, candidate) in visibleSlice.enumerated() {
                let absoluteIndex = pageStart + offset
                let measured = (candidate as NSString).size(withAttributes: [.font: font]).width
                maxWidth = max(maxWidth, measured + 68)
                let row = CandidateRowView(
                    indexText: "\(offset + 1)",
                    candidateText: candidate,
                    isSelected: absoluteIndex == clampedIndex,
                    font: font
                )
                row.translatesAutoresizingMaskIntoConstraints = false
                stackView.addArrangedSubview(row)
                NSLayoutConstraint.activate([
                    row.widthAnchor.constraint(equalTo: stackView.widthAnchor),
                    row.heightAnchor.constraint(equalToConstant: Self.rowHeight),
                ])
                subRowsHeight += Self.rowHeight + stackView.spacing
            }

            let counter = NSTextField(labelWithString: "\(clampedIndex + 1) / \(sub.candidates.count)")
            counter.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            counter.textColor = .secondaryLabelColor
            counter.alignment = .right
            counter.translatesAutoresizingMaskIntoConstraints = false
            stackView.addArrangedSubview(counter)
            NSLayoutConstraint.activate([
                counter.widthAnchor.constraint(equalTo: stackView.widthAnchor),
                counter.heightAnchor.constraint(equalToConstant: 14),
            ])
            subRowsHeight += 14 + stackView.spacing
        }

        var errorHeight: CGFloat = 0
        if let errorMessage = state.errorMessage, !errorMessage.isEmpty {
            let errorFont = NSFont.systemFont(ofSize: 11)
            let errorLabel = NSTextField(labelWithString: errorMessage)
            errorLabel.font = errorFont
            errorLabel.textColor = .systemRed
            errorLabel.lineBreakMode = .byTruncatingTail
            errorLabel.translatesAutoresizingMaskIntoConstraints = false
            stackView.addArrangedSubview(errorLabel)
            NSLayoutConstraint.activate([
                errorLabel.widthAnchor.constraint(equalTo: stackView.widthAnchor),
                errorLabel.heightAnchor.constraint(equalToConstant: 16),
            ])
            errorHeight = 16 + stackView.spacing
            let errWidth = (errorMessage as NSString).size(withAttributes: [.font: errorFont]).width + 24
            maxWidth = max(maxWidth, errWidth)
        }

        let hintText = state.subConversion == nil
            ? "Ctrl+J: かな漢字変換 / Enter: 登録 / Esc: 戻る"
            : "Space・1-9: 候補選択 / Enter: 部分確定 / Esc: 戻す"
        let hintFont = NSFont.systemFont(ofSize: 10)
        let hintLabel = NSTextField(labelWithString: hintText)
        hintLabel.font = hintFont
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.alignment = .left
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(hintLabel)
        NSLayoutConstraint.activate([
            hintLabel.widthAnchor.constraint(equalTo: stackView.widthAnchor),
            hintLabel.heightAnchor.constraint(equalToConstant: 14),
        ])
        let hintWidth = (hintText as NSString).size(withAttributes: [.font: hintFont]).width + 24
        maxWidth = max(maxWidth, hintWidth)

        let width = min(max(maxWidth, 280), 460)
        let height = Self.verticalPadding * 2
            + 20 + stackView.spacing
            + 28 + stackView.spacing
            + subRowsHeight
            + errorHeight
            + 14

        presentPanel(size: NSSize(width: width, height: height), anchorRect: anchorRect, clientWindowLevel: clientWindowLevel)
    }

    public func renderSnapshotPNG(to outputURL: URL) throws {
        visualEffectView.frame = NSRect(origin: .zero, size: currentPanelSize)
        visualEffectView.layoutSubtreeIfNeeded()
        let bounds = visualEffectView.bounds
        guard let rep = visualEffectView.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw UserDictionaryError.ioError("Failed to allocate bitmap representation")
        }
        visualEffectView.cacheDisplay(in: bounds, to: rep)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw UserDictionaryError.ioError("Failed to encode PNG snapshot")
        }
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try pngData.write(to: outputURL)
    }

    private func clearStack() {
        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    private func presentPanel(size panelSize: NSSize, anchorRect: NSRect, clientWindowLevel: CGWindowLevel) {
        currentPanelSize = panelSize
        let levelRaw = max(
            Int(clientWindowLevel) + 1,
            Int(CGWindowLevelForKey(.popUpMenuWindow))
        )
        panel.level = NSWindow.Level(rawValue: levelRaw)

        let origin = calculateOrigin(anchorRect: anchorRect, panelSize: panelSize)
        panel.setFrame(NSRect(origin: origin, size: panelSize), display: true)
        panel.orderFrontRegardless()
    }

    public func updateAnchor(anchorRect: NSRect, clientWindowLevel: CGWindowLevel) {
        guard panel.isVisible else { return }
        let levelRaw = max(
            Int(clientWindowLevel) + 1,
            Int(CGWindowLevelForKey(.popUpMenuWindow))
        )
        panel.level = NSWindow.Level(rawValue: levelRaw)
        let origin = calculateOrigin(anchorRect: anchorRect, panelSize: currentPanelSize)
        if panel.frame.origin != origin {
            panel.setFrameOrigin(origin)
        }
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

        let probeRect = NSRect(
            x: standardized.minX,
            y: standardized.minY,
            width: max(standardized.width, 1),
            height: max(standardized.height, 1)
        )
        let matchingScreen = NSScreen.screens.first { $0.frame.insetBy(dx: -2, dy: -2).intersects(probeRect) }
        if !isValidAnchor || standardized == .zero || standardized.origin == .zero || (!NSScreen.screens.isEmpty && matchingScreen == nil) {
            let mouse = NSEvent.mouseLocation
            screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
                ?? NSScreen.main
                ?? NSScreen.screens.first
            effectiveAnchor = NSRect(x: mouse.x, y: mouse.y, width: 1, height: 1)
        } else {
            screen = matchingScreen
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

        // Some clients report a zero-height rect at the top of the text cell; add one line height so the panel stays below marked text.
        let belowOffset: CGFloat = effectiveAnchor.height < 1 ? gap + 18 : gap
        var y = effectiveAnchor.minY - panelSize.height - belowOffset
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

private final class RegistrationInputBoxView: NSView {
    init(committedWord: String, subCandidate: String?) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.separatorColor.cgColor

        let font = NSFont.systemFont(ofSize: 13)
        let textField = NSTextField(labelWithString: "")
        textField.lineBreakMode = .byTruncatingHead
        textField.translatesAutoresizingMaskIntoConstraints = false

        if committedWord.isEmpty && (subCandidate == nil || subCandidate?.isEmpty == true) {
            textField.stringValue = "登録する単語を入力..."
            textField.font = font
            textField.textColor = .placeholderTextColor
        } else {
            let attributed = NSMutableAttributedString()
            if !committedWord.isEmpty {
                attributed.append(NSAttributedString(
                    string: committedWord,
                    attributes: [
                        .font: font,
                        .foregroundColor: NSColor.labelColor,
                    ]
                ))
            }
            if let subCandidate, !subCandidate.isEmpty {
                attributed.append(NSAttributedString(
                    string: subCandidate,
                    attributes: [
                        .font: font,
                        .foregroundColor: NSColor.controlAccentColor,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ]
                ))
            }
            attributed.append(NSAttributedString(
                string: "▏",
                attributes: [
                    .font: font,
                    .foregroundColor: NSColor.controlAccentColor,
                ]
            ))
            textField.attributedStringValue = attributed
        }

        addSubview(textField)
        NSLayoutConstraint.activate([
            textField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            textField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            textField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
