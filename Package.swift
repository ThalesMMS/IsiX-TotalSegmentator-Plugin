// swift-tools-version: 6.0

//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// The engine of the plug-in: what runs the models and turns their labels into
// what IsiX shows, without IsiXPluginKit, so that `swift test` checks it
// without the application. script/build.py builds it with xcodebuild (which
// compiles MLX's Metal library) and links it into the plug-in's executable.

import PackageDescription

let package = Package(
    name: "IsiXTotalSegmentator",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TotalSegmentatorPluginEngine", targets: ["TotalSegmentatorPluginEngine"])
    ],
    dependencies: [
        // The engine, at the revision the submodule is checked out at.
        .package(path: "Vendor/TotalSegmentator-Swift"),
        .package(path: "Vendor/TotalSegmentator-Swift/MLX"),
        // The version the engine pins: the plug-in points MLX at its Metal library itself.
        .package(url: "https://github.com/ml-explore/mlx-swift.git", exact: "0.32.3")
    ],
    targets: [
        .target(
            name: "TotalSegmentatorPluginEngine",
            dependencies: [
                .product(name: "TotalSegmentatorCore", package: "TotalSegmentator-Swift"),
                .product(name: "TotalSegmentatorMLXPipeline", package: "MLX"),
                .product(name: "MLX", package: "mlx-swift")
            ],
            path: "Engine/Sources"
        ),
        .testTarget(
            name: "TotalSegmentatorPluginEngineTests",
            dependencies: [
                "TotalSegmentatorPluginEngine",
                .product(name: "TotalSegmentatorCore", package: "TotalSegmentator-Swift")
            ],
            path: "Engine/Tests"
        )
    ],
    swiftLanguageModes: [.v6]
)
