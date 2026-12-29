// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Bettery",
    platforms: [
        .macOS(.v13)
    ],
    targets: [
        .executableTarget(
            name: "Bettery",
            path: "Sources/Bettery",
            resources: [
                .copy("Resources/betterywhiteicon.png"),
                .copy("Resources/betterywhitefrownicon.png"),
                .copy("Resources/betterywhiteuwuicon.png"),
                .copy("Resources/betterywhiteangryuwuicon.png"),
                .copy("Resources/betterywhiteangryicon.png")
            ]
        ),
        .testTarget(
            name: "BetteryTests",
            dependencies: ["Bettery"],
            path: "Tests/BetteryTests"
        )
    ]
)
