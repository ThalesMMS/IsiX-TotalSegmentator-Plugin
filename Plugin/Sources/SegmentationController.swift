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
import IsiXPluginKit
import TotalSegmentatorCore
import TotalSegmentatorPluginEngine

/// From the command to the result: checks the series, offers the resolutions, downloads what is missing, reads
/// the volume, runs the models, lays the labels over the series and saves them as a segmentation series.
@MainActor
final class SegmentationController {
    /// The task of the catalog the plug-in runs: the 117 structures of a CT.
    static let task = "total"

    private let context: IsiXPluginContext
    private let library: ModelLibrary
    /// True from the command until the run ends: one segmentation at a time.
    private var isBusy = false
    private var licenses: LicensesWindowController?

    init(context: IsiXPluginContext) throws {
        self.context = context
        library = try ModelLibrary()
    }

    // MARK: the command

    /// Refuses, with the reason, what cannot be segmented before anything is downloaded or read; then offers the
    /// resolutions.
    func segment(_ viewer: IsiXViewer) throws {
        guard !isBusy else { throw PluginFailure.busy }
        let series = try viewer.series()
        guard series.modality?.uppercased() == "CT" else { throw PluginFailure.notCT(series.modality) }
        let phase = series.currentPhase
        let geometries = try (0..<series.sliceCount).map { try viewer.geometry(slice: $0, phase: phase) }
        guard let first = geometries.first else { throw PluginFailure.noImages }
        let grid: VolumeGrid
        do {
            grid = try VolumeGrid(columns: first.columns, rows: first.rows, slices: geometries.map(SliceGeometry.init))
        } catch let error as VolumeGridError {
            throw PluginFailure.grid(error)
        }
        do {
            try MetalRuntime.prepare(library: context.bundle.url(forResource: "mlx", withExtension: "metallib"))
        } catch let failure as SegmentationFailure {
            throw PluginFailure.segmentation(failure)
        }
        isBusy = true
        let library = self.library
        Task { @MainActor in
            do {
                let installed = try await library.installedModels()
                let plans = try SegmentationProfile.allCases.map {
                    try library.plan(task: Self.task, profile: $0, installed: installed)
                }
                onMainRunLoop { self.offer(plans, viewer: viewer, grid: grid, phase: phase) }
            } catch {
                self.isBusy = false
                showMessage(L("TotalSegmentator"), PluginFailure.describe(any: error), style: .warning)
            }
        }
    }

    private func offer(_ plans: [TaskPlan], viewer: IsiXViewer, grid: VolumeGrid, phase: Int) {
        switch Chooser(plans: plans, structures: library.structureCount(of: Self.task)).run() {
        case .cancel:
            isBusy = false
        case .licenses:
            isBusy = false
            showLicenses()
        case .run(let plan):
            start(plan, viewer: viewer, grid: grid, phase: phase)
        }
    }

    // MARK: the run

    private struct Outcome: Sendable {
        var structures: Int
        var seconds: Double
        /// Why the segmentation series was not saved, when it was not.
        var saveFailure: String?
    }

    private func start(_ plan: TaskPlan, viewer: IsiXViewer, grid: VolumeGrid, phase: Int) {
        let library = self.library
        do {
            try context.startTask(named: L("TotalSegmentator")) { progress in
                let started = Date()
                let result: Result<Outcome, any Error>
                do {
                    result = .success(try await Self.run(plan, viewer: viewer, grid: grid, phase: phase,
                                                         library: library, progress: progress, started: started))
                } catch {
                    result = .failure(error)
                }
                await MainActor.run { self.finish(result) }
            }
        } catch {
            isBusy = false
            showMessage(L("TotalSegmentator"), PluginFailure.describe(any: error), style: .warning)
        }
    }

    private nonisolated static func run(_ plan: TaskPlan, viewer: IsiXViewer, grid: VolumeGrid, phase: Int,
                                        library: ModelLibrary, progress: IsiXTaskProgress,
                                        started: Date) async throws -> Outcome {
        var models = plan.installed
        if plan.needsDownload {
            progress.report(0, message: L("Downloading the models…"))
            models = try await library.download(plan) { completed, total in
                progress.report(Double(completed) / Double(max(total, 1)),
                                message: L("Downloading the models: %@ of %@", size(completed), size(total)))
            }
        }
        try Task.checkCancellation()
        // Before the volume is read: the run needs several times its size.
        try SegmentationRun.checkMemory(for: plan, grid: grid, models: models, library: library)

        progress.report(0, message: L("Reading the series…"))
        let source = try await readSource(viewer, phase: phase, expected: grid, progress: progress)

        let token = CancellationToken()
        let labels = try await withTaskCancellationHandler {
            try await SegmentationRun.run(plan, on: source, models: models, library: library, cancellation: token) {
                progress.report($0.fraction, message: message(for: $0))
            }
        } onCancel: {
            token.cancel()
        }
        try Task.checkCancellation()

        let layer = try LabelLayer(labels, task: plan.task, catalog: library.catalog, terminology: library.terminology)
        guard !layer.labels.isEmpty else { throw PluginFailure.nothingFound }
        let draft = try draft(of: layer, phase: phase, profile: plan.profile)
        let added = try await MainActor.run { try viewer.addMaskLayer(draft) }
        let seconds = Date().timeIntervalSince(started)

        progress.report(0, message: L("Saving the segmentation series…"))
        let options = IsiXSegmentationOptions(encoding: .labelMap, seriesDescription: draft.name,
                                              algorithmName: "TotalSegmentator",
                                              algorithmVersion: "\(library.upstreamVersion) MLX")
        do {
            _ = try await viewer.saveMaskLayer(added.id, as: options, progress: progress)
            return Outcome(structures: layer.labels.count, seconds: seconds, saveFailure: nil)
        } catch let error where !(error is CancellationError) {
            // The labels stay over the series: only the copy in the database is missing.
            return Outcome(structures: layer.labels.count, seconds: seconds, saveFailure: PluginFailure.describe(any: error))
        }
    }

    /// The viewer's volume of `phase`, checked against the grid the series had when the command was chosen.
    private nonisolated static func readSource(_ viewer: IsiXViewer, phase: Int, expected: VolumeGrid,
                                               progress: IsiXTaskProgress) async throws -> ScalarVolumeView {
        let volume = try await viewer.volume(phase: phase, progress: progress)
        guard volume.columns == expected.columns, volume.rows == expected.rows, volume.slices == expected.slices else {
            throw PluginFailure.seriesChanged
        }
        let grid: VolumeGrid
        do {
            grid = try VolumeGrid(columns: volume.columns, rows: volume.rows,
                                  slices: volume.geometries.map(SliceGeometry.init))
        } catch let error as VolumeGridError {
            throw PluginFailure.grid(error)
        }
        return try SourceVolume.view(volume.voxels, on: grid)
    }

    private nonisolated static func draft(of layer: LabelLayer, phase: Int,
                                          profile: SegmentationProfile) throws -> IsiXMaskLayerDraft {
        let storage: IsiXLabelVolume.Storage = layer.bytesPerLabel == 1 ? .uint8(layer.data) : .uint16(layer.data)
        let volume = try IsiXLabelVolume(columns: layer.columns, rows: layer.rows, slices: layer.slices, storage: storage)
        let labels = layer.labels.map { label in
            IsiXMaskLabel(value: label.value, name: label.name,
                          color: IsiXROIColor(red: label.red, green: label.green, blue: label.blue),
                          group: label.group,
                          category: IsiXCodedConcept(value: label.category.value, scheme: label.category.scheme,
                                                     meaning: label.category.meaning),
                          type: IsiXCodedConcept(value: label.type.value, scheme: label.type.scheme,
                                                 meaning: label.type.meaning))
        }
        let name = profile == .fast ? L("TotalSegmentator, fast (experimental)") : L("TotalSegmentator (experimental)")
        return IsiXMaskLayerDraft(name: name, labels: labels, volume: volume, phase: phase, opacity: 0.5)
    }

    private nonisolated static func message(for progress: RunProgress) -> String {
        let model = progress.model + 1, count = progress.modelCount
        switch progress.stage {
        case .preparing:
            return L("Model %d of %d: preparing the volume", model, count)
        case .loadingWeights:
            return L("Model %d of %d: loading the weights", model, count)
        case let .segmenting(completed, total) where total > 0:
            return L("Model %d of %d: segmenting, block %d of %d", model, count, completed, total)
        case .segmenting:
            return L("Model %d of %d: segmenting", model, count)
        case .restoring:
            return L("Model %d of %d: restoring the labels to the series", model, count)
        }
    }

    private func finish(_ result: Result<Outcome, any Error>) {
        isBusy = false
        switch result {
        case .success(let outcome):
            let duration = Duration.seconds(outcome.seconds).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))
            if let failure = outcome.saveFailure {
                showMessage(L("TotalSegmentator"),
                            L("%d structures segmented in %@ and laid over the series, but the segmentation series could not be saved: %@",
                              outcome.structures, duration, failure), style: .warning)
            } else {
                showMessage(L("TotalSegmentator"),
                            L("%d structures segmented in %@. They are laid over the series and saved as a segmentation series of the study. The result is experimental: check it before you use it.",
                              outcome.structures, duration))
            }
        case .failure(let error):
            if SegmentationFailure.classify(error) == .cancelled { return }
            showMessage(L("TotalSegmentator"), PluginFailure.describe(any: error), style: .warning)
        }
    }

    // MARK: licences and models

    func showLicenses() {
        if licenses == nil {
            licenses = LicensesWindowController(bundle: context.bundle, library: library) { [weak self] in self?.isBusy ?? false }
        }
        licenses?.present()
    }
}

#endif
