// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "NetRig",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
        .tvOS(.v17),
        .watchOS(.v10),
    ],
    products: [
        .library(name: "NetRig", targets: ["NetRig"]),
        .library(name: "NetRigMock", targets: ["NetRigMock"]),
    ],
    targets: [
        .target(
            name: "NetRig"
        ),
        .target(
            name: "NetRigMock",
            dependencies: ["NetRig"]
        ),
        .testTarget(
            name: "NetRigTests",
            dependencies: ["NetRig", "NetRigMock"]
        ),
    ]
)
