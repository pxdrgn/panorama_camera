// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "panorama_camera",
    platforms: [
        .iOS("13.0")
    ],
    products: [
        .library(name: "panorama-camera", targets: ["panorama_camera"])
    ],
    dependencies: [],
    targets: [
        .target(name: "pano_core"),
        .target(name: "panorama_camera", dependencies: ["pano_core"]),
    ]
)
