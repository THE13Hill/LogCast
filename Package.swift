// swift-tools-version: 6.0
//
//  Package.swift
//  LogCast
//
//  Purpose: SwiftPM manifest: one library product over the sources in Caster/, plus the
//  test target that runs on macOS so the suite needs no simulator.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

import PackageDescription

let package = Package(
    name: "LogCast",
    platforms: [
        .iOS(.v13),
        .macOS(.v13),
    ],
    products: [
        .library(name: "LogCast", targets: ["LogCast"]),
    ],
    targets: [
        .target(
            name: "LogCast",
            path: "Caster/Sources/LogCast",
            publicHeadersPath: "include"
        ),
        .testTarget(
            name: "LogCastTests",
            dependencies: ["LogCast"],
            path: "Caster/Tests/LogCastTests"
        ),
    ]
)
