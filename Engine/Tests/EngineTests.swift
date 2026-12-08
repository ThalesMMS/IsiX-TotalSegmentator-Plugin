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
import Testing
import TotalSegmentatorCore
@testable import TotalSegmentatorPluginEngine

/// Axial slices of 0.7 mm pixels, `spacing` apart along +z (LPS), from z = 100.
func axial(_ count: Int, spacing: Double = 2.5, start: Double = 100) -> [SliceGeometry] {
    (0..<count).map { index in
        SliceGeometry(position: SIMD3(-180, -200, start + Double(index) * spacing), rowDirection: SIMD3(1, 0, 0),
                      columnDirection: SIMD3(0, 1, 0), columnSpacing: 0.7, rowSpacing: 0.8)
    }
}

@Suite struct VolumeGridTests {
    @Test func axialSeriesGivesTheRASAffine() throws {
        let grid = try VolumeGrid(columns: 512, rows: 400, slices: axial(40))
        #expect(grid.dimensionsXYZ == [512, 400, 40])
        #expect(abs(grid.sliceSpacing - 2.5) < 1e-9)
        // x: +L in LPS is -R; y: +P is -A; z stays.
        let expected: [Double] = [-0.7, 0, 0, 180,
                                  0, -0.8, 0, 200,
                                  0, 0, 2.5, 100,
                                  0, 0, 0, 1]
        for (value, wanted) in zip(grid.affine.values, expected) { #expect(abs(value - wanted) < 1e-9) }
        // The last voxel lies where the last slice puts it.
        let corner = grid.affine.transform([511, 399, 39])
        #expect(abs(corner[0] - (180 - 511 * 0.7)) < 1e-9)
        #expect(abs(corner[1] - (200 - 399 * 0.8)) < 1e-9)
        #expect(abs(corner[2] - (100 + 39 * 2.5)) < 1e-9)
    }

    @Test func slicesFromHeadToFeetGiveANegativeStep() throws {
        let grid = try VolumeGrid(columns: 8, rows: 8, slices: axial(5, spacing: -1.25, start: 0))
        #expect(abs(grid.affine[2, 2] + 1.25) < 1e-9)
        #expect(abs(grid.sliceSpacing - 1.25) < 1e-9)
    }

    @Test func roundedPositionsAreAccepted() throws {
        var slices = axial(10, spacing: 0.625)
        for index in slices.indices { slices[index].position.z = (slices[index].position.z * 10).rounded() / 10 }
        _ = try VolumeGrid(columns: 8, rows: 8, slices: slices)
    }

    @Test func aMissingSliceIsRefused() {
        var slices = axial(10)
        slices.remove(at: 4)
        #expect(throws: VolumeGridError.self) { try VolumeGrid(columns: 8, rows: 8, slices: slices) }
        do {
            _ = try VolumeGrid(columns: 8, rows: 8, slices: slices)
        } catch let VolumeGridError.unevenSlices(deviation) {
            #expect(deviation > 1)
        } catch {
            Issue.record("unexpected \(error)")
        }
        for spacing in [0.625, 5.0] {
            for missing in [1, 4, 8] {
                var thin = axial(10, spacing: spacing)
                thin.remove(at: missing)
                #expect(throws: VolumeGridError.self) { try VolumeGrid(columns: 8, rows: 8, slices: thin) }
            }
            var repeated = axial(10, spacing: spacing)
            repeated.insert(repeated[5], at: 5)
            #expect(throws: VolumeGridError.self) { try VolumeGrid(columns: 8, rows: 8, slices: repeated) }
        }
    }

    @Test func aLocalizerAmongTheSlicesIsRefused() {
        var slices = axial(10)
        slices[3].rowDirection = SIMD3(0, 1, 0)
        slices[3].columnDirection = SIMD3(0, 0, -1)
        #expect(throws: VolumeGridError.mixedOrientations) { try VolumeGrid(columns: 8, rows: 8, slices: slices) }
    }

    @Test func gantryTiltIsRefused() {
        let tilt = 15.0 * Double.pi / 180
        let slices = (0..<10).map { index in
            SliceGeometry(position: SIMD3(0, Double(index) * 2 * sin(tilt), Double(index) * 2 * cos(tilt)),
                          rowDirection: SIMD3(1, 0, 0), columnDirection: SIMD3(0, 1, 0), columnSpacing: 1, rowSpacing: 1)
        }
        do {
            _ = try VolumeGrid(columns: 8, rows: 8, slices: slices)
            Issue.record("a tilted series was accepted")
        } catch let VolumeGridError.tiltedSlices(degrees) {
            #expect(abs(degrees - 15) < 0.01)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func oneImageAndMissingSpacingAreRefused() {
        #expect(throws: VolumeGridError.tooFewSlices(1)) { try VolumeGrid(columns: 8, rows: 8, slices: axial(1)) }
        var slices = axial(4)
        slices[0].columnSpacing = 0
        #expect(throws: VolumeGridError.invalidSpacing) { try VolumeGrid(columns: 8, rows: 8, slices: slices) }
        #expect(throws: VolumeGridError.invalidSpacing) {
            try VolumeGrid(columns: 8, rows: 8, slices: axial(4, spacing: 0))
        }
    }

    @Test func theSourceViewReadsTheValuesInPlace() throws {
        let grid = try VolumeGrid(columns: 3, rows: 2, slices: axial(2))
        let voxels = (0..<12).map { Float($0) - 1000 }
        let view = try SourceVolume.view(voxels, on: grid)
        #expect(view[2, 1, 1] == Double(voxels[(1 * 2 + 1) * 3 + 2]))
        #expect(view[0, 0, 0] == -1000)
        #expect(throws: VolumeGridError.voxelCountMismatch) { try SourceVolume.view([0, 1], on: grid) }
    }
}

@Suite struct LabelLayerTests {
    @Test func onlyThePresentStructuresBecomeLabelsWithTheirTerminology() throws {
        let catalog = try TaskCatalog.bundled(), terminology = try LabelTerminology.bundled()
        let names = try #require(catalog.record("total")?.labels)
        let dimensions = try VolumeDimensions([4, 3, 2])
        var values = [UInt8](repeating: 0, count: dimensions.count)
        values[0] = 1; values[5] = 1; values[23] = 5
        let volume = try LabelVolume(dimensions: dimensions, affine: .identity, labels: names, storage: .uint8(values))
        let layer = try LabelLayer(volume, task: "total", catalog: catalog, terminology: terminology)
        #expect(layer.labels.map(\.value) == [1, 5])
        #expect(layer.labels.map(\.voxelCount) == [2, 1])
        #expect(layer.labels[0].structure == names[1])
        #expect(layer.bytesPerLabel == 1)
        #expect(layer.data == Data(values))
        let spleen = layer.labels[0]
        #expect(!spleen.name.isEmpty)
        #expect(spleen.type.scheme != "99TSSWIFT")
        #expect(spleen.group == "Organs")
        #expect((0...1).contains(spleen.red) && (0...1).contains(spleen.green) && (0...1).contains(spleen.blue))
    }

    @Test func sixteenBitLabelsStayInTheMachineOrder() throws {
        let catalog = try TaskCatalog.bundled(), terminology = try LabelTerminology.bundled()
        let dimensions = try VolumeDimensions([2, 1, 1])
        let volume = try LabelVolume(dimensions: dimensions, affine: .identity, labels: [300: "a_b", 2: "c"],
                                     storage: .uint16([300, 2]))
        let layer = try LabelLayer(volume, task: "unknown", catalog: catalog, terminology: terminology)
        #expect(layer.bytesPerLabel == 2)
        #expect(layer.data == Data([0x2C, 0x01, 0x02, 0x00]))
        #expect(layer.labels.map(\.name) == ["C", "A b"])
        #expect(layer.labels.allSatisfy { $0.group == nil })
    }

    @Test func sixteenBitStorageOfSmallLabelsNarrowsToBytes() throws {
        let catalog = try TaskCatalog.bundled(), terminology = try LabelTerminology.bundled()
        let volume = try LabelVolume(dimensions: try VolumeDimensions([3, 1, 1]), affine: .identity,
                                     labels: [7: "liver"], storage: .uint16([0, 7, 7]))
        let layer = try LabelLayer(volume, task: "total", catalog: catalog, terminology: terminology)
        #expect(layer.bytesPerLabel == 1)
        #expect(layer.data == Data([0, 7, 7]))
    }
}

@Suite struct ModelLibraryTests {
    func library() throws -> ModelLibrary {
        try ModelLibrary(root: FileManager.default.temporaryDirectory.appendingPathComponent("ts-plan-\(UUID())"))
    }

    @Test func standardTotalDownloadsItsFiveHostedModels() throws {
        let library = try library()
        let plan = try library.plan(task: "total", profile: .standard, installed: [:])
        #expect(plan.datasets == [291, 292, 293, 294, 295])
        #expect(plan.downloads.map(\.dataset) == plan.datasets)
        #expect(plan.unavailable.isEmpty && plan.isAvailable && plan.needsDownload)
        #expect(plan.downloadBytes == plan.downloads.reduce(0) { $0 + $1.bytes })
        #expect(plan.downloads.allSatisfy { $0.origin == .hosted && $0.license == .open })
    }

    @Test func installedModelsAreNotDownloadedAgain() throws {
        let library = try library()
        let installed = [291: URL(fileURLWithPath: "/models/291"), 293: URL(fileURLWithPath: "/models/293")]
        let plan = try library.plan(task: "total", profile: .standard, installed: installed)
        #expect(plan.installed == installed)
        #expect(plan.downloads.map(\.dataset) == [292, 294, 295])
        let ready = try library.plan(task: "total", profile: .standard,
                                     installed: Dictionary(uniqueKeysWithValues: (291...295).map { ($0, URL(fileURLWithPath: "/m/\($0)")) }))
        #expect(!ready.needsDownload && ready.isAvailable)
    }

    @Test func aModelTheCatalogDoesNotHostIsUnavailable() throws {
        let library = try library()
        let plan = try library.plan(task: "total", profile: .fast, installed: [:])
        #expect(plan.datasets == [297])
        let hosted = library.bundles.bundles.contains { $0.dataset == 297 && $0.origin == .hosted }
        #expect(plan.isAvailable == hosted)
        #expect(plan.unavailable == (hosted ? [] : [297]))
        let installed = try library.plan(task: "total", profile: .fast, installed: [297: URL(fileURLWithPath: "/m/297")])
        #expect(installed.isAvailable && !installed.needsDownload)
    }

    @Test func theFolderComesFromTheEnvironmentOrApplicationSupport() {
        #expect(ModelLibrary.defaultRoot(environment: [ModelLibrary.rootVariable: "/tmp/models"]).path == "/tmp/models")
        #expect(ModelLibrary.defaultRoot(environment: [:]).path.hasSuffix("Application Support/IsiX/TotalSegmentator/Models"))
    }
}

@Suite struct RunProgressTests {
    @Test func theFractionGrowsAcrossModelsAndStages() {
        var progress = RunProgress(model: 0, modelCount: 5, stage: .preparing)
        var last = -1.0
        for model in 0..<5 {
            progress.model = model
            for stage: RunProgress.Stage in [.preparing, .loadingWeights, .segmenting(completed: 0, total: 10),
                                             .segmenting(completed: 5, total: 10), .segmenting(completed: 10, total: 10),
                                             .restoring] {
                progress.stage = stage
                #expect(progress.fraction >= last)
                last = progress.fraction
            }
        }
        #expect(last <= 1 && last > 0.98)
        #expect(RunProgress(model: 7, modelCount: 0, stage: .segmenting(completed: 3, total: 0)).fraction <= 1)
    }

    @Test func engineErrorsAreClassified() {
        #expect(SegmentationFailure.classify(CancellationError()) == .cancelled)
        #expect(SegmentationFailure.classify(TSError.cancelled) == .cancelled)
        #expect(SegmentationFailure.classify(TSError.invalid("x")) == nil)
        #expect(SegmentationFailure.classify(SegmentationFailure.noAppleSiliconGPU) == .noAppleSiliconGPU)
    }

    @Test func aMacLimitsARunToTheGPUWorkingSet() {
        let gib: UInt64 = 1 << 30
        // macOS reports no limit of its own: the working set less the footprint.
        #expect(SegmentationRun.availableBytes(reported: nil, footprint: 3 * gib, workingSet: 16 * gib) == Int(13 * gib))
        #expect(SegmentationRun.availableBytes(reported: nil, footprint: 17 * gib, workingSet: 16 * gib) == 0)
        // A limit the system reports wins.
        #expect(SegmentationRun.availableBytes(reported: 2 * gib, footprint: 3 * gib, workingSet: 16 * gib) == Int(2 * gib))
        // Nothing known: no refusal.
        #expect(SegmentationRun.availableBytes(reported: nil, footprint: nil, workingSet: 16 * gib) == nil)
        #expect(SegmentationRun.availableBytes(reported: nil, footprint: 3 * gib, workingSet: nil) == nil)
        // This Mac: a GPU and a footprint, so a value.
        #expect(SegmentationRun.availableBytes() != nil)
    }
}
