//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Metal
import MLX
import TotalSegmentatorCore
import TotalSegmentatorMLXPipeline

/// Why a run cannot start or did not end with labels, in terms the user can act on.
public enum SegmentationFailure: Error, Equatable, Sendable {
    /// MLX needs the GPU of a Mac with Apple silicon.
    case noAppleSiliconGPU
    /// The plug-in's Metal library is missing or unreadable: without it MLX would stop the application.
    case metalLibrary(String)
    case insufficientMemory(requiredBytes: Int, availableBytes: Int)
    /// Another segmentation of this application is running.
    case alreadyRunning
    /// The task's region was not found, so its model did not run.
    case regionNotFound([String])
    case cancelled
    /// No network connection while a model was downloaded.
    case offline
    /// The disk lacks room for a download and its installed copy.
    case insufficientStorage(requiredBytes: Int64, availableBytes: Int64)
    /// The server of the models answered with this HTTP status.
    case downloadServer(status: Int)
    /// A downloaded file did not match the catalog; it was deleted.
    case downloadCorrupted(file: String)
    /// The catalog offers no download of this model.
    case notHosted(dataset: Int)

    /// The failure an error of the engine stands for, or nil for one to report as it is.
    public static func classify(_ error: any Error) -> SegmentationFailure? {
        if let failure = error as? SegmentationFailure { return failure }
        if error is CancellationError { return .cancelled }
        if let error = error as? TSError, case .cancelled = error { return .cancelled }
        if let error = error as? MLXVolumePipelineError {
            switch error {
            case .alreadyRunning: return .alreadyRunning
            case let .insufficientMemory(required, available):
                return .insufficientMemory(requiredBytes: required, availableBytes: available)
            }
        }
        if let error = error as? MLXModelDownloader.Failure {
            switch error {
            case .offline: return .offline
            case let .insufficientStorage(required, available):
                return .insufficientStorage(requiredBytes: required, availableBytes: available)
            case let .server(status): return .downloadServer(status: status)
            case let .corrupted(file): return .downloadCorrupted(file: file)
            case let .notHosted(dataset): return .notHosted(dataset: dataset)
            }
        }
        if let error = error as? URLError, error.code == .notConnectedToInternet || error.code == .networkConnectionLost {
            return .offline
        }
        return nil
    }
}

/// The GPU and the Metal library MLX runs on.
public enum MetalRuntime {
    /// Checks that this Mac has a GPU MLX runs on and that `library` is a Metal library it can load, then points
    /// MLX at it. Call before anything of MLX: MLX stops the process when it finds no library, and an error of
    /// its own cannot be caught.
    public static func prepare(library: URL?) throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7) else {
            throw SegmentationFailure.noAppleSiliconGPU
        }
        guard let library, FileManager.default.fileExists(atPath: library.path) else {
            throw SegmentationFailure.metalLibrary("The plug-in has no Metal library (Contents/Resources/mlx.metallib).")
        }
        do {
            _ = try device.makeLibrary(URL: library)
        } catch {
            throw SegmentationFailure.metalLibrary("The plug-in's Metal library cannot be loaded: \(error.localizedDescription)")
        }
        if GPU.metallib != library { GPU.metallib = library }
    }
}

/// Where a run is: the model among the task's, and its stage.
public struct RunProgress: Sendable, Equatable {
    public enum Stage: Sendable, Equatable {
        case preparing
        case loadingWeights
        case segmenting(completed: Int, total: Int)
        case restoring
    }

    /// Zero-based, out of `modelCount`.
    public var model: Int
    public var modelCount: Int
    public var stage: Stage

    /// From 0 to 1 over the whole run: each model takes an equal share, most of it its blocks.
    public var fraction: Double {
        let within: Double = switch stage {
        case .preparing: 0
        case .loadingWeights: 0.05
        case let .segmenting(completed, total): 0.1 + 0.85 * (total > 0 ? min(Double(completed) / Double(total), 1) : 0)
        case .restoring: 0.95
        }
        let count = max(modelCount, 1)
        return min(max((Double(min(model, count - 1)) + within) / Double(count), 0), 1)
    }
}

/// One run of a task on a volume.
public enum SegmentationRun {
    /// The memory the run asks for at its peak, and what this process may still allocate, in bytes.
    public static func memory(for plan: TaskPlan, grid: VolumeGrid, models: [Int: URL],
                              library: ModelLibrary) throws -> (required: Int, available: Int?) {
        let required = try MLXPresetPipeline.estimatedAdmissionBytes(
            dimensionsXYZ: grid.dimensionsXYZ, spacingXYZ: grid.spacingXYZ, task: plan.task,
            profile: plan.profile.catalogName, catalog: library.catalog,
            bundle: { dataset in try bundle(dataset, in: models) })
        return (required, availableBytes())
    }

    /// What this process may still allocate, or nil when it cannot be told.
    ///
    /// iOS reports the process's own limit, which the engine reads. macOS reports none, so the engine's value is
    /// nil there and a run was never refused, however large the series. On a Mac the bound is the GPU's: MLX keeps
    /// its arrays in Metal buffers, and macOS keeps those within the device's recommended working set; past it
    /// Metal pages them out or refuses them, and MLX fails to allocate. The process footprint counts those buffers
    /// and the rest the process holds, the series included, so what is left is the working set less the footprint.
    static func availableBytes() -> Int? {
        let memory = MLXProcessMemory.current()
        return availableBytes(reported: memory?.availableBytes, footprint: memory?.footprintBytes,
                              workingSet: MTLCreateSystemDefaultDevice()?.recommendedMaxWorkingSetSize)
    }

    /// What is left: the limit the system `reported` for this process when it reports one, otherwise the GPU's
    /// `workingSet` less the process `footprint`.
    static func availableBytes(reported: UInt64?, footprint: UInt64?, workingSet: UInt64?) -> Int? {
        if let reported { return Int(clamping: reported) }
        guard let footprint, let workingSet, workingSet > 0 else { return nil }
        return Int(clamping: workingSet > footprint ? workingSet - footprint : 0)
    }

    /// Throws `insufficientMemory` when the run would not fit in what this process may still allocate. This
    /// refuses before the volume is read; the engine checks again before each model only where the system
    /// reports a limit of the process, which macOS does not.
    public static func checkMemory(for plan: TaskPlan, grid: VolumeGrid, models: [Int: URL],
                                   library: ModelLibrary) throws {
        let (required, available) = try memory(for: plan, grid: grid, models: models, library: library)
        if let available, available < required {
            throw SegmentationFailure.insufficientMemory(requiredBytes: required, availableBytes: available)
        }
    }

    /// The labels of `plan`'s task on `source`, on its grid. Cancelling `cancellation` stops the run at its next
    /// check, with `TSError.cancelled`.
    public static func run(_ plan: TaskPlan, on source: ScalarVolumeView, models: [Int: URL], library: ModelLibrary,
                           cancellation: CancellationToken,
                           progress: @escaping @Sendable (RunProgress) -> Void) async throws -> LabelVolume {
        let state = ProgressState(modelCount: plan.datasets.count)
        let result = try await MLXPresetPipeline.shared.run(
            source: source, task: plan.task, profile: plan.profile.catalogName, catalog: library.catalog,
            bundle: { dataset in try bundle(dataset, in: models) },
            cancellation: cancellation,
            step: { step in progress(state.update { $0.model = step.index; $0.modelCount = step.count; $0.stage = .preparing }) },
            stage: { stage in
                progress(state.update {
                    switch stage {
                    case .prepare: $0.stage = .preparing
                    case .loadWeights: $0.stage = .loadingWeights
                    case .patchInference: $0.stage = .segmenting(completed: 0, total: 0)
                    case .restore: $0.stage = .restoring
                    }
                })
            },
            progress: { completed, total in progress(state.update { $0.stage = .segmenting(completed: completed, total: total) }) })
        switch result {
        case let .segmented(labels, _): return labels
        case let .regionNotFound(regionLabels): throw SegmentationFailure.regionNotFound(regionLabels)
        }
    }

    static func bundle(_ dataset: Int, in models: [Int: URL]) throws -> URL {
        guard let url = models[dataset] else { throw TSError.invalid("The model of dataset \(dataset) is not installed") }
        return url
    }

    /// The last progress, shared by the engine's callbacks.
    private final class ProgressState: @unchecked Sendable {
        private let lock = NSLock()
        private var value: RunProgress

        init(modelCount: Int) { value = RunProgress(model: 0, modelCount: max(modelCount, 1), stage: .preparing) }

        func update(_ change: (inout RunProgress) -> Void) -> RunProgress {
            lock.lock(); defer { lock.unlock() }
            change(&value)
            return value
        }
    }
}
