// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacToolbox",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MacToolbox", targets: ["MacToolbox"]),
        .library(name: "ToolboxCore", targets: ["ToolboxCore"]),
        .library(name: "ColabCore", targets: ["ColabCore"]),
        .library(name: "ColabModule", targets: ["ColabModule"]),
        .library(name: "SystemMonitorCore", targets: ["SystemMonitorCore"]),
        .library(name: "SystemMonitorModule", targets: ["SystemMonitorModule"])
    ],
    targets: [
        .target(
            name: "ToolboxCore",
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny")
            ]
        ),
        .target(
            name: "ColabCore",
            dependencies: ["ToolboxCore"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny")
            ]
        ),
        .target(
            name: "ColabModule",
            dependencies: ["ToolboxCore", "ColabCore"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny")
            ]
        ),
        .target(
            name: "SystemMonitorCore",
            dependencies: ["ToolboxCore"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny")
            ]
        ),
        .target(
            name: "SystemMonitorModule",
            dependencies: ["ToolboxCore", "SystemMonitorCore"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny")
            ]
        ),
        .executableTarget(
            name: "MacToolbox",
            dependencies: [
                "ToolboxCore",
                "ColabCore",
                "ColabModule",
                "SystemMonitorCore",
                "SystemMonitorModule"
            ],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny")
            ]
        ),
        .testTarget(
            name: "ColabCoreTests",
            dependencies: ["ToolboxCore", "ColabCore", "SystemMonitorCore"]
        )
    ]
)
