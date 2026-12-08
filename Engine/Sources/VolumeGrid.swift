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
import simd

/// Where one image of a series lies, in DICOM patient coordinates (LPS, millimetres).
public struct SliceGeometry: Sendable, Equatable {
    /// The centre of the first pixel.
    public var position: SIMD3<Double>
    /// The direction in which the column index grows, along a row.
    public var rowDirection: SIMD3<Double>
    /// The direction in which the row index grows, down a column.
    public var columnDirection: SIMD3<Double>
    /// Millimetres between the centres of adjacent columns.
    public var columnSpacing: Double
    /// Millimetres between the centres of adjacent rows.
    public var rowSpacing: Double

    public init(position: SIMD3<Double>, rowDirection: SIMD3<Double>, columnDirection: SIMD3<Double>,
                columnSpacing: Double, rowSpacing: Double) {
        self.position = position
        self.rowDirection = rowDirection
        self.columnDirection = columnDirection
        self.columnSpacing = columnSpacing
        self.rowSpacing = rowSpacing
    }
}

/// Why the images of a series make no volume the models can read.
public enum VolumeGridError: Error, Equatable, Sendable {
    /// The models segment a volume, not one image.
    case tooFewSlices(Int)
    /// A pixel spacing, or the distance between slices, is missing or zero.
    case invalidSpacing
    /// The image orientation is missing or its directions are not perpendicular unit vectors.
    case invalidOrientation
    /// The images are not all parallel, or not all of one pixel spacing (a localizer, a reformat, a mixed series).
    case mixedOrientations
    /// The slices are not evenly spaced: one is missing, repeated, or out of place. The deviation is in millimetres.
    case unevenSlices(maximumDeviation: Double)
    /// The slices are stacked along a direction that is not the normal of the images (gantry tilt).
    case tiltedSlices(degrees: Double)
    /// The voxels do not fill the grid.
    case voxelCountMismatch
}

/// The grid of a series as the models read it: x along the columns of an image, y along its rows, z from the
/// first slice to the last, and the affine from voxel indices to RAS millimetres, as NIfTI gives it.
public struct VolumeGrid: Sendable {
    public let columns: Int
    public let rows: Int
    public let slices: Int
    public let affine: Affine
    /// Millimetres between the centres of adjacent slices.
    public let sliceSpacing: Double
    public let columnSpacing: Double
    public let rowSpacing: Double

    /// The fewest slices taken for a volume.
    public static let minimumSlices = 2
    /// How far, in length of the difference of unit vectors, the directions of two images may differ (about 0.06°).
    static let directionTolerance = 1e-3
    /// The largest angle between the stacking direction and the normal of the images.
    static let maximumTiltDegrees = 1.0

    /// The grid of `slices`, in the order of the viewer's slices. Throws `VolumeGridError` when they make no
    /// regular volume: the models resample the volume as a regular grid, and labels computed on another would
    /// land in the wrong places.
    public init(columns: Int, rows: Int, slices: [SliceGeometry]) throws {
        guard slices.count >= Self.minimumSlices else { throw VolumeGridError.tooFewSlices(slices.count) }
        let first = slices[0]
        guard columns > 0, rows > 0,
              first.columnSpacing.isFinite, first.rowSpacing.isFinite,
              first.columnSpacing > 0, first.rowSpacing > 0 else { throw VolumeGridError.invalidSpacing }
        let rowLength = simd_length(first.rowDirection), columnLength = simd_length(first.columnDirection)
        guard rowLength.isFinite, columnLength.isFinite, abs(rowLength - 1) < 0.01, abs(columnLength - 1) < 0.01,
              abs(simd_dot(first.rowDirection, first.columnDirection)) < 0.01 else {
            throw VolumeGridError.invalidOrientation
        }
        let row = simd_normalize(first.rowDirection), column = simd_normalize(first.columnDirection)
        for slice in slices.dropFirst() {
            guard simd_length(slice.rowDirection) > 0, simd_length(slice.columnDirection) > 0,
                  simd_length(simd_normalize(slice.rowDirection) - row) < Self.directionTolerance,
                  simd_length(simd_normalize(slice.columnDirection) - column) < Self.directionTolerance,
                  abs(slice.columnSpacing - first.columnSpacing) <= 1e-3 * first.columnSpacing,
                  abs(slice.rowSpacing - first.rowSpacing) <= 1e-3 * first.rowSpacing else {
                throw VolumeGridError.mixedOrientations
            }
        }
        let step = (slices[slices.count - 1].position - first.position) / Double(slices.count - 1)
        let spacing = simd_length(step)
        guard spacing.isFinite, spacing > 1e-3 else { throw VolumeGridError.invalidSpacing }
        // Positions are written with few decimals (0.1 mm on some scanners). A fifth of the spacing, or 0.1 mm,
        // absorbs that rounding and still refuses a missing or repeated slice, which leaves the step measured
        // from the first and last slices off by about half a spacing in the middle of the series.
        let tolerance = max(0.1, 0.2 * spacing)
        var deviation = 0.0
        for (index, slice) in slices.enumerated() {
            deviation = max(deviation, simd_length(slice.position - (first.position + step * Double(index))))
        }
        guard deviation <= tolerance else { throw VolumeGridError.unevenSlices(maximumDeviation: deviation) }
        let normal = simd_normalize(simd_cross(row, column))
        let cosine = min(1, abs(simd_dot(step / spacing, normal)))
        let tilt = acos(cosine) * 180 / .pi
        guard tilt <= Self.maximumTiltDegrees else { throw VolumeGridError.tiltedSlices(degrees: tilt) }

        // Voxel (x, y, z) lies at position + row * x * columnSpacing + column * y * rowSpacing + step * z in LPS;
        // RAS turns the first two axes around.
        let axes = [row * first.columnSpacing, column * first.rowSpacing, step, first.position]
        var values = [Double]()
        for axis in 0..<3 {
            let sign = axis < 2 ? -1.0 : 1.0
            values.append(contentsOf: axes.map { $0[axis] * sign })
        }
        values.append(contentsOf: [0, 0, 0, 1])
        self.columns = columns
        self.rows = rows
        self.slices = slices.count
        self.affine = try Affine(values)
        _ = try affine.inverse()
        self.sliceSpacing = spacing
        self.columnSpacing = first.columnSpacing
        self.rowSpacing = first.rowSpacing
    }

    public var voxelCount: Int { columns * rows * slices }
    public var dimensionsXYZ: [Int] { [columns, rows, slices] }
    public var spacingXYZ: [Double] { [columnSpacing, rowSpacing, sliceSpacing] }
}

/// The volume the models read, from the values of a viewer.
public enum SourceVolume {
    /// A view of `voxels`, Float32 modality values (Hounsfield units for CT) in the grid's order: x fastest, then
    /// y, then z. The values are copied once into the buffer the models resample from.
    public static func view(_ voxels: [Float], on grid: VolumeGrid) throws -> ScalarVolumeView {
        let dimensions = try VolumeDimensions(grid.dimensionsXYZ)
        guard voxels.count == dimensions.count else { throw VolumeGridError.voxelCountMismatch }
        let data = voxels.withUnsafeBytes { Data($0) }
        let samples = ScalarSampleBuffer(data: data, format: .float32,
                                         slopes: Array(repeating: 1, count: grid.slices),
                                         intercepts: Array(repeating: 0, count: grid.slices))
        return try ScalarVolumeView(dimensions: dimensions, affine: grid.affine, samples: samples)
    }
}
