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
import TotalSegmentatorCore
import TotalSegmentatorMLXPipeline

/// The resolution a task runs at.
public enum SegmentationProfile: String, Sendable, CaseIterable {
    /// The task's own models (1.5 mm for `total`).
    case standard
    /// One coarser model (3 mm for `total`): faster, less precise.
    case fast

    var catalogName: TaskCatalog.ProfileName {
        switch self {
        case .standard: .standard
        case .fast: .fast
        }
    }
}

/// What a run of a task needs: the models installed, the ones to download, and the ones that can be neither.
public struct TaskPlan: Sendable {
    public let task: String
    public let profile: SegmentationProfile
    /// Every model the task runs, by dataset, in the order it runs them.
    public let datasets: [Int]
    /// The installed models among them.
    public let installed: [Int: URL]
    /// The models to download, by dataset.
    public let downloads: [ModelBundleCatalog.Entry]
    /// The models that are neither installed nor offered for download.
    public let unavailable: [Int]
    /// Why the catalog does not run this profile, when it does not.
    public let unsupportedReason: String?

    public var downloadBytes: Int64 { downloads.reduce(0) { $0 + $1.bytes } }
    /// Whether the task can run, after the downloads.
    public var isAvailable: Bool { unsupportedReason == nil && unavailable.isEmpty }
    public var needsDownload: Bool { !downloads.isEmpty }
}

/// The models of the plug-in: the catalogs of the engine, and the folder the downloaded models are installed in.
public struct ModelLibrary: Sendable {
    public let root: URL
    public let catalog: TaskCatalog
    public let bundles: ModelBundleCatalog
    public let terminology: LabelTerminology

    /// The version of TotalSegmentator the catalog follows, `2.18.0`.
    public var upstreamVersion: String { catalog.upstream.version }
    /// The number of structures `task` labels.
    public func structureCount(of task: String) -> Int { catalog.record(task)?.labels.count ?? 0 }

    /// The environment variable that replaces the folder of the models, for tests and for a shared copy.
    public static let rootVariable = "ISIX_TOTALSEGMENTATOR_MODELS"

    public init(root: URL = ModelLibrary.defaultRoot()) throws {
        self.root = root
        catalog = try TaskCatalog.bundled()
        bundles = try ModelBundleCatalog.bundled()
        terminology = try LabelTerminology.bundled()
    }

    /// `Application Support/IsiX/TotalSegmentator/Models` of the user (of the application's container when it is
    /// sandboxed), or the folder `ISIX_TOTALSEGMENTATOR_MODELS` names.
    public static func defaultRoot(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = environment[rootVariable], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("IsiX/TotalSegmentator/Models", isDirectory: true)
    }

    /// The installed models that pass the store's integrity check, by dataset; of two precisions of one dataset,
    /// the one the catalog offers for download.
    public func installedModels() async throws -> [Int: URL] {
        let models = try await MLXModelStore.shared.installedModels(in: root)
        var result = [Int: URL]()
        for model in models {
            let offered = bundles.bundles.first { $0.dataset == model.dataset && $0.origin == .hosted }?.dtype
            if result[model.dataset] == nil || model.precision == offered { result[model.dataset] = model.directory }
        }
        return result
    }

    /// What a run of `task` at `profile` needs, given the installed models.
    public func plan(task: String, profile: SegmentationProfile, installed: [Int: URL]) throws -> TaskPlan {
        guard let record = catalog.record(task), let settings = record.profiles[profile.catalogName] else {
            throw TSError.unsupported("The catalog has no \(task) \(profile.rawValue)")
        }
        let reason = record.availability.status == .supported ? settings.unsupportedReason
            : (record.availability.reason ?? "The catalog does not run \(task)")
        let datasets = reason == nil ? try catalog.datasets(task: task, profile: profile.catalogName)
            : (settings.parts?.map(\.dataset) ?? settings.datasets)
        var have = [Int: URL](), downloads = [ModelBundleCatalog.Entry](), unavailable = [Int]()
        for dataset in datasets {
            if let url = installed[dataset] {
                have[dataset] = url
            } else if let entry = bundles.bundles.first(where: {
                $0.dataset == dataset && $0.origin == .hosted && $0.license == .open
            }), bundles.download != nil {
                downloads.append(entry)
            } else {
                unavailable.append(dataset)
            }
        }
        return TaskPlan(task: task, profile: profile, datasets: datasets, installed: have, downloads: downloads,
                        unavailable: unavailable, unsupportedReason: reason)
    }

    /// Downloads the models `plan` lacks, each verified against the catalog before it is installed, and returns
    /// every model of the plan by dataset. A cancelled or interrupted download resumes where it stopped the next
    /// time. `progress` receives the bytes done and the bytes of every download of the plan.
    public func download(_ plan: TaskPlan,
                         progress: @escaping @Sendable (_ completed: Int64, _ total: Int64) -> Void) async throws
        -> [Int: URL] {
        var models = plan.installed
        let total = plan.downloadBytes
        var finished: Int64 = 0
        for entry in plan.downloads {
            try Task.checkCancellation()
            let before = finished
            models[entry.dataset] = try await MLXModelDownloader.shared.download(entry, into: root) { step in
                progress(before + step.completedBytes, total)
            }
            finished += entry.bytes
            progress(finished, total)
        }
        return models
    }

    /// Removes every installed model and every partial download.
    public func removeAll() async throws {
        let models = try await MLXModelStore.shared.installedModels(in: root)
        for model in models { try await MLXModelStore.shared.remove(model.directory, from: root) }
        for entry in bundles.bundles where entry.origin == .hosted {
            try await MLXModelDownloader.shared.discardPartialDownload(of: entry, in: root)
        }
    }

    /// The bytes the installed models take on disk.
    public func installedBytes() async throws -> Int64 {
        let models = try await MLXModelStore.shared.installedModels(in: root)
        return models.reduce(0) { $0 + $1.bytes }
    }
}
