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
#if arch(arm64)
import TotalSegmentatorPluginEngine
#endif

private final class BundleToken {}

/// The text of `key` in the language of the application, from the plug-in's Localizable.strings; the key is
/// the English text.
func L(_ key: String) -> String {
    Bundle(for: BundleToken.self).localizedString(forKey: key, value: key, table: nil)
}

func L(_ key: String, _ arguments: any CVarArg...) -> String {
    String(format: L(key), arguments: arguments)
}

/// `bytes` as Finder writes a file size, with a figure for nothing too ("0 KB", not "Zero KB").
func size(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowsNonnumericFormatting = false
    return formatter.string(fromByteCount: bytes)
}

/// `value` with the decimal separator of the user's region, as the sizes beside it have it.
func number(_ value: Double) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.maximumFractionDigits = 1
    return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
}

#if arch(arm64)
/// Why the plug-in refused a series or a run stopped, in a sentence the user can act on.
enum PluginFailure: LocalizedError {
    case busy
    case notCT(String?)
    case noImages
    case grid(VolumeGridError)
    case segmentation(SegmentationFailure)
    case seriesChanged
    case nothingFound

    var errorDescription: String? {
        switch self {
        case .busy:
            return L("A TotalSegmentator segmentation is already running. Wait for it to end, or cancel it in the Activity window.")
        case .notCT(let modality?) where !modality.isEmpty:
            return L("TotalSegmentator segments CT series. This series is %@.", modality)
        case .notCT:
            return L("TotalSegmentator segments CT series. This series has no modality.")
        case .noImages:
            return L("The series has no image.")
        case .grid(let error):
            return Self.describe(error)
        case .segmentation(let failure):
            return Self.describe(failure)
        case .seriesChanged:
            return L("The series changed while it was read. Run TotalSegmentator again.")
        case .nothingFound:
            return L("The models found no structure in this series.")
        }
    }

    static func describe(_ error: VolumeGridError) -> String {
        switch error {
        case .tooFewSlices:
            return L("TotalSegmentator segments a volume: this series has a single image.")
        case .invalidSpacing:
            return L("The series has no usable pixel spacing or slice spacing.")
        case .invalidOrientation:
            return L("The images of the series have no usable orientation.")
        case .mixedOrientations:
            return L("The images of the series are not all parallel and of one pixel spacing. Open a series of one acquisition, without localizers or reformats.")
        case .unevenSlices(let deviation):
            return L("The slices of the series are not evenly spaced (one lies %.1f mm from its place): a slice may be missing or repeated.", deviation)
        case .tiltedSlices(let degrees):
            return L("The slices of the series are tilted by %.1f° (gantry tilt). Reformat the series to axial slices first.", degrees)
        case .voxelCountMismatch:
            return L("The series changed while it was read. Run TotalSegmentator again.")
        }
    }

    static func describe(_ failure: SegmentationFailure) -> String {
        switch failure {
        case .noAppleSiliconGPU:
            return L("TotalSegmentator needs a Mac with Apple silicon.")
        case .metalLibrary(let detail):
            return L("The plug-in is damaged (%@). Install it again.", detail)
        case let .insufficientMemory(required, available):
            return L("Not enough memory for this series: the segmentation needs %@ and %@ are free. Close other windows or applications, or choose Fast, and try again.",
                     size(Int64(required)), size(Int64(available)))
        case .alreadyRunning:
            return L("A TotalSegmentator segmentation is already running. Wait for it to end, or cancel it in the Activity window.")
        case .regionNotFound(let labels):
            return L("The region to segment was not found (%@).", labels.joined(separator: ", "))
        case .cancelled:
            return L("The segmentation was cancelled.")
        case .offline:
            return L("The models could not be downloaded: there is no network connection. What was downloaded is kept and the next try continues from there.")
        case let .insufficientStorage(required, available):
            return L("Not enough free disk space to download the models: %@ needed, %@ free.", size(required), size(available))
        case .downloadServer(let status):
            return L("The server of the models answered with the error %d. Try again later.", status)
        case .downloadCorrupted(let file):
            return L("A downloaded file (%@) did not match the catalog and was deleted. Try again.", file)
        case .notHosted:
            return L("This model is not offered for download yet.")
        }
    }

    /// The sentence for any error of a run.
    static func describe(any error: any Error) -> String {
        if let failure = error as? PluginFailure { return failure.errorDescription ?? "\(failure)" }
        if let error = error as? VolumeGridError { return describe(error) }
        if let failure = SegmentationFailure.classify(error) { return describe(failure) }
        if let error = error as? LocalizedError, let description = error.errorDescription { return description }
        return error.localizedDescription
    }
}
#endif

/// Runs `body` from the main run loop rather than from a block of the main queue, so that a modal window it opens
/// leaves the main queue free for the application while it is up.
@MainActor
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) {
    RunLoop.main.perform(inModes: [.common]) {
        MainActor.assumeIsolated { body() }
    }
}

/// A modal message, from the main run loop.
@MainActor
func showMessage(_ title: String, _ text: String, style: NSAlert.Style = .informational) {
    onMainRunLoop {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

#if arch(arm64)
extension SliceGeometry {
    init(_ geometry: IsiXImageGeometry) {
        self.init(position: SIMD3(geometry.imagePosition.x, geometry.imagePosition.y, geometry.imagePosition.z),
                  rowDirection: SIMD3(geometry.rowDirection.x, geometry.rowDirection.y, geometry.rowDirection.z),
                  columnDirection: SIMD3(geometry.columnDirection.x, geometry.columnDirection.y,
                                         geometry.columnDirection.z),
                  columnSpacing: geometry.columnSpacing, rowSpacing: geometry.rowSpacing)
    }
}
#endif
