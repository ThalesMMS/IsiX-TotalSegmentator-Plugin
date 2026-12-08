//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import TotalSegmentatorPluginEngine

/// The licences and notices of the plug-in, of what it links and of the downloaded models, and the folder of the
/// models, which the user can open or empty.
@MainActor
final class LicensesWindowController: NSWindowController {
    private let bundle: Bundle
    private let library: ModelLibrary
    /// Whether a segmentation is running, which uses the models.
    private let isBusy: @MainActor () -> Bool
    private let text = NSTextView()
    private let models = NSTextField(labelWithString: "")
    private let removeButton = NSButton()

    init(bundle: Bundle, library: ModelLibrary, isBusy: @escaping @MainActor () -> Bool) {
        self.bundle = bundle
        self.library = library
        self.isBusy = isBusy
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 560),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        window.title = L("TotalSegmentator Licenses and Models")
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 320)
        super.init(window: window)
        build(in: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func present() {
        text.string = licenseText()
        refreshModels()
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    private func build(in window: NSWindow) {
        text.isEditable = false
        text.isRichText = false
        text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = text
        scroll.borderType = .bezelBorder

        let show = NSButton(title: L("Show Models in Finder"), target: self, action: #selector(showModels(_:)))
        removeButton.title = L("Delete Downloaded Models…")
        removeButton.bezelStyle = .rounded
        removeButton.target = self
        removeButton.action = #selector(removeModels(_:))
        models.lineBreakMode = .byTruncatingMiddle
        models.textColor = .secondaryLabelColor
        models.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [models, show, removeButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let content = NSStackView(views: [scroll, buttons])
        content.orientation = .vertical
        content.spacing = 12
        content.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        content.translatesAutoresizingMaskIntoConstraints = false
        let view = NSView()
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.topAnchor.constraint(equalTo: view.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16)
        ])
        window.contentView = view
    }

    /// The plug-in's notice, then every licence text it carries, then the licence and notice of the downloaded
    /// models, which come with them.
    private func licenseText() -> String {
        var parts = [String]()
        let folder = bundle.resourceURL?.appendingPathComponent("Licenses", isDirectory: true)
        if let folder, let notice = try? String(contentsOf: folder.appendingPathComponent("NOTICE.txt"), encoding: .utf8) {
            parts.append(notice)
        }
        if let folder, let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) {
            let texts = files.compactMap { $0 as? URL }
                .filter { $0.pathExtension == "txt" && $0.lastPathComponent != "NOTICE.txt" }
                .sorted { $0.path < $1.path }
            for file in texts {
                guard let body = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let name = file.path.replacingOccurrences(of: folder.path + "/", with: "")
                parts.append("==== \(name) ====\n\n\(body)")
            }
        }
        return parts.joined(separator: "\n\n")
    }

    private func refreshModels() {
        let library = self.library
        Task { @MainActor in
            let installed = (try? await library.installedModels()) ?? [:]
            let bytes = (try? await library.installedBytes()) ?? 0
            self.removeButton.isEnabled = !installed.isEmpty || FileManager.default.fileExists(atPath: library.root.path)
            self.models.stringValue = installed.isEmpty ? L("No model downloaded.")
                : L("%d models, %@, in %@", installed.count, size(bytes), library.root.path)
            var text = self.text.string
            for directory in installed.values.sorted(by: { $0.path < $1.path }) {
                for name in ["LICENSE-TotalSegmentator.txt", "NOTICE.txt"] {
                    let file = directory.appendingPathComponent(name)
                    guard let body = try? String(contentsOf: file, encoding: .utf8) else { continue }
                    text += "\n\n==== \(L("Model")) \(directory.lastPathComponent.prefix(3)): \(name) ====\n\n\(body)"
                }
                break  // The models of the catalog share one licence and notice.
            }
            self.text.string = text
        }
    }

    @objc private func showModels(_ sender: Any?) {
        let root = library.root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([root])
    }

    @objc private func removeModels(_ sender: Any?) {
        guard !isBusy() else {
            showMessage(L("TotalSegmentator"), L("A segmentation is running with these models. Delete them after it ends."))
            return
        }
        let alert = NSAlert()
        alert.messageText = L("Delete the downloaded models?")
        alert.informativeText = L("They are downloaded again the next time TotalSegmentator runs.")
        alert.addButton(withTitle: L("Delete"))
        alert.addButton(withTitle: L("Cancel"))
        alert.buttons[0].hasDestructiveAction = true
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self, !self.isBusy() else { return }
            let library = self.library
            Task { @MainActor in
                do {
                    try await library.removeAll()
                } catch {
                    showMessage(L("TotalSegmentator"), PluginFailure.describe(any: error), style: .warning)
                }
                self.text.string = self.licenseText()
                self.refreshModels()
            }
        }
    }
}
