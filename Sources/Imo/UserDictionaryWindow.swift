import AppKit
import Foundation
import ImoCore

@MainActor
public final class UserDictionaryWindowController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let store: UserDictionaryStore
    private let window: NSWindow
    private let pathLabel: NSTextField
    private let reloadButton: NSButton
    private let tableView: NSTableView
    private let readingField: NSTextField
    private let wordField: NSTextField
    private let posPopUp: NSPopUpButton
    private let addButton: NSButton
    private let removeButton: NSButton
    private let statusLabel: NSTextField

    private var entries: [UserDictionaryEntry] = []
    private var warnings: [UserDictionaryWarning] = []
    private var lastFingerprint: UserDictionaryFileFingerprint?
    private var hasCentered = false
    nonisolated(unsafe) private var changeObserver: NSObjectProtocol?

    public init(store: UserDictionaryStore = UserDictionaryStore()) {
        self.store = store

        let contentSize = NSSize(width: 560, height: 420)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Imo ユーザ辞書"
        window.minSize = NSSize(width: 480, height: 340)
        window.isReleasedWhenClosed = false

        let pathLabel = NSTextField(labelWithString: store.fileURL.path)
        pathLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.toolTip = store.fileURL.path
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathLabel.translatesAutoresizingMaskIntoConstraints = false

        let reloadButton = NSButton(title: "再読み込み", target: nil, action: nil)
        reloadButton.bezelStyle = .rounded
        reloadButton.controlSize = .small
        reloadButton.setContentHuggingPriority(.required, for: .horizontal)
        reloadButton.translatesAutoresizingMaskIntoConstraints = false

        let tableView = NSTableView()
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.rowHeight = 24

        let readingColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("reading"))
        readingColumn.title = "よみ"
        readingColumn.width = 160
        readingColumn.minWidth = 90
        tableView.addTableColumn(readingColumn)

        let wordColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("word"))
        wordColumn.title = "単語"
        wordColumn.width = 240
        wordColumn.minWidth = 120
        tableView.addTableColumn(wordColumn)

        let posColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pos"))
        posColumn.title = "品詞"
        posColumn.width = 100
        posColumn.minWidth = 70
        tableView.addTableColumn(posColumn)

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.documentView = tableView
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let readingLabel = NSTextField(labelWithString: "よみ")
        readingLabel.font = NSFont.systemFont(ofSize: 12)
        readingLabel.translatesAutoresizingMaskIntoConstraints = false

        let readingField = NSTextField()
        readingField.placeholderString = "おおみ / oomi"
        readingField.font = NSFont.systemFont(ofSize: 13)
        readingField.translatesAutoresizingMaskIntoConstraints = false

        let wordLabel = NSTextField(labelWithString: "単語")
        wordLabel.font = NSFont.systemFont(ofSize: 12)
        wordLabel.translatesAutoresizingMaskIntoConstraints = false

        let wordField = NSTextField()
        wordField.placeholderString = "大見"
        wordField.font = NSFont.systemFont(ofSize: 13)
        wordField.translatesAutoresizingMaskIntoConstraints = false

        let posLabel = NSTextField(labelWithString: "品詞")
        posLabel.font = NSFont.systemFont(ofSize: 12)
        posLabel.translatesAutoresizingMaskIntoConstraints = false

        let posPopUp = NSPopUpButton()
        posPopUp.addItems(withTitles: UserDictionaryPartOfSpeech.allCases.map(\.rawValue))
        posPopUp.translatesAutoresizingMaskIntoConstraints = false

        let addButton = NSButton(title: "追加", target: nil, action: nil)
        addButton.bezelStyle = .rounded
        addButton.keyEquivalent = "\r"
        addButton.setContentHuggingPriority(.required, for: .horizontal)
        addButton.translatesAutoresizingMaskIntoConstraints = false

        let statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let removeButton = NSButton(title: "削除", target: nil, action: nil)
        removeButton.bezelStyle = .rounded
        removeButton.isEnabled = false
        removeButton.setContentHuggingPriority(.required, for: .horizontal)
        removeButton.translatesAutoresizingMaskIntoConstraints = false

        self.window = window
        self.pathLabel = pathLabel
        self.reloadButton = reloadButton
        self.tableView = tableView
        self.readingField = readingField
        self.wordField = wordField
        self.posPopUp = posPopUp
        self.addButton = addButton
        self.removeButton = removeButton
        self.statusLabel = statusLabel

        super.init()

        window.delegate = self
        tableView.dataSource = self
        tableView.delegate = self
        readingField.delegate = self
        wordField.delegate = self

        reloadButton.target = self
        reloadButton.action = #selector(reloadAction(_:))
        addButton.target = self
        addButton.action = #selector(addAction(_:))
        removeButton.target = self
        removeButton.action = #selector(removeAction(_:))

        let contentView = NSView(frame: NSRect(origin: .zero, size: contentSize))
        contentView.wantsLayer = true
        window.backgroundColor = .windowBackgroundColor
        window.contentView = contentView

        let addSpacer = NSTextField(labelWithString: " ")
        addSpacer.font = NSFont.systemFont(ofSize: 12)
        addSpacer.translatesAutoresizingMaskIntoConstraints = false

        readingLabel.setContentHuggingPriority(.required, for: .vertical)
        wordLabel.setContentHuggingPriority(.required, for: .vertical)
        posLabel.setContentHuggingPriority(.required, for: .vertical)
        pathLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        wordField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        readingField.setContentHuggingPriority(.required, for: .horizontal)
        posPopUp.setContentHuggingPriority(.required, for: .horizontal)

        contentView.addSubview(pathLabel)
        contentView.addSubview(reloadButton)
        contentView.addSubview(scrollView)
        contentView.addSubview(readingLabel)
        contentView.addSubview(readingField)
        contentView.addSubview(wordLabel)
        contentView.addSubview(wordField)
        contentView.addSubview(posLabel)
        contentView.addSubview(posPopUp)
        contentView.addSubview(addSpacer)
        contentView.addSubview(addButton)
        contentView.addSubview(statusLabel)
        contentView.addSubview(removeButton)

        NSLayoutConstraint.activate([
            pathLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: reloadButton.leadingAnchor, constant: -8),
            pathLabel.centerYAnchor.constraint(equalTo: reloadButton.centerYAnchor),

            reloadButton.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            reloadButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            scrollView.topAnchor.constraint(equalTo: reloadButton.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            scrollView.bottomAnchor.constraint(equalTo: readingLabel.topAnchor, constant: -12),

            readingLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            readingLabel.bottomAnchor.constraint(equalTo: readingField.topAnchor, constant: -3),
            readingField.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            readingField.widthAnchor.constraint(equalToConstant: 150),
            readingField.bottomAnchor.constraint(equalTo: removeButton.topAnchor, constant: -12),

            wordLabel.leadingAnchor.constraint(equalTo: readingField.trailingAnchor, constant: 8),
            wordLabel.bottomAnchor.constraint(equalTo: wordField.topAnchor, constant: -3),
            wordField.leadingAnchor.constraint(equalTo: readingField.trailingAnchor, constant: 8),
            wordField.trailingAnchor.constraint(equalTo: posPopUp.leadingAnchor, constant: -8),
            wordField.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            wordField.centerYAnchor.constraint(equalTo: readingField.centerYAnchor),

            posLabel.leadingAnchor.constraint(equalTo: posPopUp.leadingAnchor),
            posLabel.bottomAnchor.constraint(equalTo: posPopUp.topAnchor, constant: -3),
            posPopUp.trailingAnchor.constraint(equalTo: addButton.leadingAnchor, constant: -8),
            posPopUp.widthAnchor.constraint(equalToConstant: 104),
            posPopUp.centerYAnchor.constraint(equalTo: readingField.centerYAnchor),

            addSpacer.leadingAnchor.constraint(equalTo: addButton.leadingAnchor),
            addSpacer.bottomAnchor.constraint(equalTo: addButton.topAnchor, constant: -3),
            addButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            addButton.centerYAnchor.constraint(equalTo: readingField.centerYAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: removeButton.leadingAnchor, constant: -8),
            statusLabel.centerYAnchor.constraint(equalTo: removeButton.centerYAnchor),

            removeButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            removeButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
        ])

        Self.installMainMenuIfNeeded()
        changeObserver = DistributedNotificationCenter.default().addObserver(
            forName: UserDictionaryStore.changeNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadIfChanged()
            }
        }
        reloadFromStore()
    }

    deinit {
        if let changeObserver {
            DistributedNotificationCenter.default().removeObserver(changeObserver)
        }
    }

    private static func installMainMenuIfNeeded() {
        // LSUIElement apps without a nib have no main menu, so Cmd+C/V/X/A/Z/W do not reach text fields otherwise.
        guard NSApp.mainMenu == nil else { return }
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "閉じる", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: "やり直す", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    public func showWindow() {
        reloadFromStore()
        NSApp.activate()
        if !hasCentered {
            window.center()
            hasCentered = true
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.makeFirstResponder(readingField)
    }

    public func renderSnapshotPNG(to outputURL: URL) throws {
        reloadFromStore()
        guard let contentView = window.contentView else {
            throw UserDictionaryError.ioError("Window contentView is missing")
        }
        // View-based NSTableView only instantiates row views once its window has a backing store.
        let savedOrigin = window.frame.origin
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.setFrameOrigin(savedOrigin)
        }
        window.displayIfNeeded()
        contentView.layoutSubtreeIfNeeded()
        tableView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        tableView.layoutSubtreeIfNeeded()
        tableView.displayIfNeeded()
        window.displayIfNeeded()
        let bounds = contentView.bounds
        guard let foregroundRep = contentView.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw UserDictionaryError.ioError("Failed to allocate bitmap representation")
        }
        contentView.cacheDisplay(in: bounds, to: foregroundRep)

        let scale = max(1, Int(foregroundRep.pixelsWide) / max(1, Int(bounds.width)))
        let pxWidth = Int(bounds.width) * scale
        let pxHeight = Int(bounds.height) * scale
        guard let canvasRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxWidth,
            pixelsHigh: pxHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw UserDictionaryError.ioError("Failed to allocate snapshot canvas")
        }
        canvasRep.size = bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvasRep)
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        foregroundRep.draw(in: bounds)
        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = canvasRep.representation(using: .png, properties: [:]) else {
            throw UserDictionaryError.ioError("Failed to encode PNG snapshot")
        }
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try pngData.write(to: outputURL)
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        reloadIfChanged()
    }

    private func reloadIfChanged() {
        if store.fingerprint() != lastFingerprint {
            reloadFromStore()
        }
    }

    private func reloadFromStore() {
        let snapshot = store.load()
        entries = snapshot.entries
        warnings = snapshot.warnings
        lastFingerprint = store.fingerprint()
        tableView.reloadData()
        updateRemoveButtonState()
        updateDefaultStatusMessage()
    }

    private func updateRemoveButtonState() {
        removeButton.isEnabled = !tableView.selectedRowIndexes.isEmpty
    }

    private func updateDefaultStatusMessage() {
        if !warnings.isEmpty {
            statusLabel.textColor = .systemOrange
            statusLabel.stringValue = "警告: 読み込みできない行が \(warnings.count) 件あります（\(entries.count) 件登録済み）"
        } else {
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.stringValue = "\(entries.count) 件登録済み"
        }
    }

    private func showError(_ message: String) {
        statusLabel.textColor = .systemRed
        statusLabel.stringValue = message
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === readingField else {
            return
        }
        let raw = readingField.stringValue
        if raw.isEmpty {
            updateDefaultStatusMessage()
            return
        }
        do {
            let normalized = try UserDictionaryStore.normalizeReading(raw)
            statusLabel.textColor = .secondaryLabelColor
            if normalized != raw {
                statusLabel.stringValue = "登録よみ: \(normalized)"
            } else {
                updateDefaultStatusMessage()
            }
        } catch {
            showError("\(error)")
        }
    }

    @objc private func reloadAction(_ sender: Any?) {
        reloadFromStore()
    }

    @objc private func addAction(_ sender: Any?) {
        let posTitle = posPopUp.selectedItem?.title ?? UserDictionaryPartOfSpeech.properNoun.rawValue
        let pos = UserDictionaryPartOfSpeech.parse(posTitle) ?? .properNoun
        do {
            let entry = try UserDictionaryEntry(
                reading: readingField.stringValue,
                word: wordField.stringValue,
                partOfSpeech: pos
            )
            let changed = try store.add(entry)
            readingField.stringValue = ""
            wordField.stringValue = ""
            reloadFromStore()
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.stringValue = changed
                ? "追加しました: \(entry.reading) → \(entry.word)"
                : "すでに登録済みです: \(entry.reading) → \(entry.word)"
            window.makeFirstResponder(readingField)
        } catch {
            showError("\(error)")
        }
    }

    @objc private func removeAction(_ sender: Any?) {
        let selected = tableView.selectedRowIndexes
        guard !selected.isEmpty else { return }
        let remaining = entries.enumerated()
            .filter { !selected.contains($0.offset) }
            .map(\.element)
        do {
            try store.save(remaining)
            reloadFromStore()
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.stringValue = "\(selected.count) 件削除しました"
        } catch {
            showError("\(error)")
        }
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        updateRemoveButtonState()
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < entries.count, let identifier = tableColumn?.identifier else {
            return nil
        }
        let entry = entries[row]
        let text: String
        switch identifier.rawValue {
        case "reading": text = entry.reading
        case "word": text = entry.word
        case "pos": text = entry.partOfSpeech.rawValue
        default: text = ""
        }

        let cellID = NSUserInterfaceItemIdentifier("cell.\(identifier.rawValue)")
        if let reused = tableView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView {
            reused.textField?.stringValue = text
            return reused
        }

        let cell = NSTableCellView()
        cell.identifier = cellID
        let textField = NSTextField(labelWithString: text)
        textField.font = NSFont.systemFont(ofSize: 13)
        textField.lineBreakMode = .byTruncatingTail
        textField.translatesAutoresizingMaskIntoConstraints = false
        cell.textField = textField
        cell.addSubview(textField)
        NSLayoutConstraint.activate([
            textField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
