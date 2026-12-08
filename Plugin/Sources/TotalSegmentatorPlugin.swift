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
public final class TotalSegmentatorPlugin: IsiXPlugin {
    private var controller: SegmentationController?

    public init() {}

    public func activate(with context: IsiXPluginContext) throws {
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
    }

    public func deactivate() {
        controller = nil
    }
}
