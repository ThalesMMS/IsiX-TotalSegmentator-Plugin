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

/// A coded concept of a segment: a code value, its scheme and its meaning.
public struct SegmentCode: Sendable, Equatable {
    public let value: String
    public let scheme: String
    public let meaning: String
}

/// One structure of a segmentation, as a mask layer shows it and a segmentation series records it.
public struct SegmentLabel: Sendable, Equatable {
    /// The value of the structure's voxels.
    public let value: Int
    /// The model's name for the structure, `kidney_left`.
    public let structure: String
    /// The name shown to the user.
    public let name: String
    /// From 0 to 1.
    public let red: Double
    public let green: Double
    public let blue: Double
    /// The part of the task the structure belongs to (organs, vertebrae, ...), when the task has parts.
    public let group: String?
    public let category: SegmentCode
    public let type: SegmentCode
    /// The structure's voxels.
    public let voxelCount: Int
}

/// The labels of a run, laid out as a mask layer takes them: one label per voxel, slice after slice in the order
/// of the viewer's slices, row after row, in the machine's byte order; 0 is no structure.
public struct LabelLayer: Sendable {
    public let columns: Int
    public let rows: Int
    public let slices: Int
    /// 1 or 2.
    public let bytesPerLabel: Int
    public let data: Data
    /// The structures present, by value. A structure without a voxel is left out: a segmentation series
    /// records a segment for each label of the layer.
    public let labels: [SegmentLabel]

    public init(_ volume: LabelVolume, task: String, catalog: TaskCatalog, terminology: LabelTerminology) throws {
        var counts = [Int](repeating: 0, count: 65536)
        switch volume.storage {
        case .uint8(let values):
            values.withUnsafeBufferPointer { values in for value in values { counts[Int(value)] += 1 } }
        case .uint16(let values):
            values.withUnsafeBufferPointer { values in for value in values { counts[Int(value)] += 1 } }
        }
        let groups = Self.groups(of: task, in: catalog)
        labels = volume.labels.keys.sorted().compactMap { value in
            guard counts[value] > 0, let structure = volume.labels[value] else { return nil }
            let entry = terminology.entry(task: task, structure: structure, label: value)
            return SegmentLabel(value: value, structure: structure,
                                name: entry.displayName ?? Self.readableName(structure),
                                red: Double(entry.red) / 255, green: Double(entry.green) / 255,
                                blue: Double(entry.blue) / 255, group: groups[structure],
                                category: SegmentCode(entry.category), type: SegmentCode(entry.type),
                                voxelCount: counts[value])
        }
        let largest = volume.labels.keys.max() ?? 0
        columns = volume.dimensions.width
        rows = volume.dimensions.height
        slices = volume.dimensions.depth
        switch volume.storage {
        case .uint8(let values):
            bytesPerLabel = 1
            data = Data(values)
        case .uint16(let values) where largest <= Int(UInt8.max):
            // Every label fits a byte: half the memory for the layer and the saved series.
            bytesPerLabel = 1
            data = Data(values.map { UInt8(truncatingIfNeeded: $0) })
        case .uint16(let values):
            bytesPerLabel = 2
            data = values.withUnsafeBytes { Data($0) }
        }
    }

    /// The part of the task each structure belongs to, from the parts of its profiles: `class_map_part_organs`
    /// gives "Organs".
    static func groups(of task: String, in catalog: TaskCatalog) -> [String: String] {
        guard let record = catalog.record(task) else { return [:] }
        var groups = [String: String]()
        for profile in record.profiles.values {
            for part in profile.parts ?? [] {
                let name = readableName(part.name.replacingOccurrences(of: "class_map_part_", with: ""))
                for structure in part.labels.values where groups[structure] == nil { groups[structure] = name }
            }
        }
        return groups
    }

    /// `kidney_left` gives "Kidney left".
    static func readableName(_ structure: String) -> String {
        let words = structure.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

extension SegmentCode {
    init(_ code: LabelTerminology.Code) {
        self.init(value: code.value, scheme: code.scheme, meaning: code.meaning)
    }
}
