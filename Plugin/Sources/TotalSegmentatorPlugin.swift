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
import IsiXPluginKit

/// The plug-in's entry point, named by NSPrincipalClass as
/// `IsiXTotalSegmentator.TotalSegmentatorPlugin`.
///
/// One command segments the CT series of the frontmost viewer; another shows the licences and the downloaded
/// models. Nothing of MLX runs while the plug-in loads: the GPU and the Metal library are checked when the user
/// asks for a segmentation.
///
/// MLX runs only on the GPU of Apple silicon. A universal build adds an x86_64 slice without the engine, so that
/// an IsiX running as x86_64 (on an Intel Mac, or under Rosetta) loads the plug-in and its command says why it
/// cannot segment there, rather than refusing the plug-in for its architecture.
public final class TotalSegmentatorPlugin: IsiXPlugin {
    #if arch(arm64)
    private var controller: SegmentationController?
    #endif

    public init() {}

    public func activate(with context: IsiXPluginContext) throws {
        #if arch(arm64)
        let controller = try SegmentationController(context: context)
        self.controller = controller
        try context.register(IsiXCommand(id: "segment", title: L("TotalSegmentator…"), placement: .roiTools,
                                         requirement: .viewer)) { invocation in
            guard let viewer = invocation.viewer else { return }
            try controller.segment(viewer)
        }
        try context.register(IsiXCommand(id: "licenses", title: L("TotalSegmentator Licenses and Models…"),
                                         placement: .other)) { _ in
            controller.showLicenses()
        }
        #else
        try context.register(IsiXCommand(id: "segment", title: L("TotalSegmentator…"), placement: .roiTools,
                                         requirement: .viewer)) { _ in
            showMessage(L("TotalSegmentator"), Self.isTranslated
                ? L("IsiX is running under Rosetta, and TotalSegmentator runs only on Apple silicon. Quit IsiX, turn off “Open using Rosetta” in its Get Info window in the Finder, and open it again.")
                : L("TotalSegmentator needs a Mac with Apple silicon (M1 or later): its models run on that GPU."),
                        style: .warning)
        }
        #endif
    }

    public func deactivate() {
        #if arch(arm64)
        controller = nil
        #endif
    }

    #if !arch(arm64)
    /// Whether this x86_64 process runs under Rosetta, on a Mac with Apple silicon.
    private static var isTranslated: Bool {
        var translated: Int32 = 0
        var length = MemoryLayout<Int32>.size
        return sysctlbyname("sysctl.proc_translated", &translated, &length, nil, 0) == 0 && translated == 1
    }
    #endif
}
