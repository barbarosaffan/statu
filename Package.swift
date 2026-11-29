// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Statu",
    platforms: [
        .macOS(.v27)
    ],
    products: [
        .executable(name: "Statu", targets: ["Statu"]),
        .library(name: "StatuCore", targets: ["StatuCore"])
    ],
    targets: [
        .target(
            name: "StatuCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Network"),
                .linkedFramework("Foundation")
            ]
        ),
        .executableTarget(
            name: "Statu",
            dependencies: ["StatuCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "StatuTests",
            dependencies: ["StatuCore"]
        )
    ]
)
