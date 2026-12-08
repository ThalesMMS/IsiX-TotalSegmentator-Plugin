//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// MLX runs only on Apple silicon: the x86_64 slice of the plug-in leaves this out (TotalSegmentatorPlugin).
#if arch(arm64)
import AppKit
import TotalSegmentatorPluginEngine

/// Asks which resolution to run, says what it downloads, and starts nothing until the user clicks.
@MainActor
final class Chooser: NSObject {
    enum Answer {
        case run(TaskPlan)
        case licenses
        case cancel
    }

    private let plans: [TaskPlan]
    private let alert = NSAlert()
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let status = NSTextField(wrappingLabelWithString: "")

    init(plans: [TaskPlan], structures: Int) {
        self.plans = plans
        super.init()
        alert.messageText = L("TotalSegmentator (experimental)")
        alert.informativeText = L("Segments %d structures of this CT on this Mac's GPU. The result is laid over the series as a mask and saved as a segmentation series of the study. It is experimental and is not meant for diagnosis.", structures)
        alert.addButton(withTitle: L("Segment"))
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: L("Licenses and Models…"))
        popup.autoenablesItems = false
        for plan in plans {
            popup.addItem(withTitle: Self.title(of: plan))
            popup.lastItem?.isEnabled = plan.isAvailable
        }
        let first = plans.firstIndex { $0.isAvailable } ?? 0
        popup.selectItem(at: first)
        popup.target = self
        popup.action = #selector(choose(_:))

        let label = NSTextField(labelWithString: L("Resolution:"))
        let row = NSStackView(views: [label, popup])
        row.orientation = .horizontal
        row.spacing = 8
        status.preferredMaxLayoutWidth = 360
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [row, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 360, height: 90)
        alert.accessoryView = stack
        update()
    }

    func run() -> Answer {
        alert.layout()
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .run(plans[popup.indexOfSelectedItem])
        case .alertThirdButtonReturn: return .licenses
        default: return .cancel
        }
    }

    @objc private func choose(_ sender: Any?) {
        update()
    }

    private func update() {
        let plan = plans[popup.indexOfSelectedItem]
        let button = alert.buttons[0]
        button.isEnabled = plan.isAvailable
        if !plan.isAvailable {
            button.title = L("Segment")
            status.stringValue = plan.unsupportedReason.map { L("This resolution does not run: %@", $0) }
                ?? L("The model of this resolution is not offered for download yet.")
        } else if plan.needsDownload {
            button.title = L("Download %@ and Segment", size(plan.downloadBytes))
            status.stringValue = L("Downloads %@ of models from github.com/ThalesMMS/TotalSegmentator-MLX, once: they then stay on this Mac. The images never leave it.",
                                   size(plan.downloadBytes))
        } else {
            button.title = L("Segment")
            status.stringValue = L("The models are on this Mac. The images never leave it.")
        }
    }

    static func title(of plan: TaskPlan) -> String {
        let count = plan.datasets.count
        return switch plan.profile {
        case .standard: count == 1 ? L("Standard: %@ mm, one model", number(1.5))
                                   : L("Standard: %@ mm, %d models", number(1.5), count)
        case .fast: count == 1 ? L("Fast: %@ mm, one model", number(3)) : L("Fast: %@ mm, %d models", number(3), count)
        }
    }
}

#endif
