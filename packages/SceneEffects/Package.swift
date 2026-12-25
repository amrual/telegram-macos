// swift-tools-version:5.9

import PackageDescription

#if os(macOS)
let onMac = Context.environment["LOOM_PORTABLE"] != "1"
#else
let onMac = false
#endif
let geometry: Target.Dependency = .product(name: "LoomGeometry", package: "Loom")
let models: [Target.Dependency] = ["RadialDust", "SceneSimulation", "SceneEffectsCore"]
let macProducts: [Product] = onMac ? [.library(name: "InteractiveDiamond", targets: ["InteractiveDiamond"])] : []
let macPackages: [Package.Dependency] = onMac ? [
    .package(name: "PlatformMac", path: "../PlatformMac"),
    .package(name: "MetalEngine", path: "../../submodules/telegram-ios/submodules/MetalEngine"),
    .package(name: "LoomAppKit", path: "../LoomAppKit"),
] : []
let macTargets: [Target] = onMac ? [
    .target(name: "InteractiveDiamond", dependencies: ["SceneSimulation", "SceneEffectsCore", .product(name: "LoomUI", package: "Loom")]
        + ["InputDataUI", "MetalEngine", "PlatformServices", "SharedCore", "TelegramTheme"].map { .product(name: $0, package: $0) }),
] : []
let macTestDependencies: [Target.Dependency] = onMac ? [
    "InteractiveDiamond",
    .product(name: "LoomAppKit", package: "LoomAppKit"), .product(name: "PlatformMac", package: "PlatformMac"),
] : []
let macTests = [
    "CustomReactionEffectTests.swift", "DustEffectsTests.swift", "SceneEffectsShaderLibraryTests.swift",
    "ThemeDissolveCoverTests.swift", "ThemeDissolveTests.swift",
]

let package = Package(
    name: "SceneEffects",
    platforms: [.macOS(.v10_13)],
    products: [
        .library(
            name: "SceneEffects",
            targets: ["SceneEffects"]),
    ] + macProducts,
    dependencies: [
        .package(name: "PlatformServices", path: "../PlatformServices"),
        .package(name: "SharedCore", path: "../SharedCore"),
        .package(name: "LottiePlayer", path: "../LottiePlayer"),
        .package(name: "TelegramContext", path: "../TelegramContext"),
        .package(name: "TelegramTheme", path: "../TelegramTheme"),
        .package(name: "InputDataUI", path: "../InputDataUI"),
        .package(name: "Loom", path: "../Loom"),
        .package(name: "LoomTelegram", path: "../LoomTelegram"),
    ] + macPackages,
    targets: [
        .target(name: "SceneSimulation", dependencies: [geometry], path: "Simulation"),
        .target(name: "RadialDust", dependencies: ["SceneSimulation", geometry], path: "Sources/DustLayer/RadialDust"),
        .target(name: "SceneEffectsCore", dependencies: [geometry]),
        .testTarget(name: "SceneEffectsCoreTests", dependencies: ["SceneEffectsCore", "SceneSimulation", "RadialDust"]),
        .target(
            name: "SceneEffects",
            dependencies: models + [
                .product(name: "PlatformServices", package: "PlatformServices"),
                .product(name: "SharedCore", package: "SharedCore"),
                .product(name: "LottiePlayer", package: "LottiePlayer", condition: nil),
                .product(name: "TelegramContext", package: "TelegramContext", condition: nil),
                .product(name: "TelegramTheme", package: "TelegramTheme", condition: nil),
                .product(name: "InputDataUI", package: "InputDataUI", condition: nil),
                .product(name: "LoomCore", package: "Loom"),
                .product(name: "LoomUI", package: "Loom"),
                .product(name: "LoomTelegram", package: "LoomTelegram"),
            ],
            path: "Sources",
            exclude: ["DustLayer/RadialDust", "InteractiveDiamond", "Loom", "SceneEffectsCore"],
            plugins: [
                .plugin(name: "LoomScreensPlugin", package: "LoomTelegram"),
            ]),
    ] + macTargets + [
        .testTarget(
            name: "SceneEffectsTests",
            dependencies: [
                "SceneEffects",
                .product(name: "SharedCore", package: "SharedCore"),
                .product(name: "InputDataUI", package: "InputDataUI"), .product(name: "LoomCore", package: "Loom"), .product(name: "LoomUI", package: "Loom"),
            ] + macTestDependencies,
            path: "Tests/SceneEffectsTests",
            exclude: onMac ? [] : macTests),
    ]
)
