// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Beiral",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0")
    ],
    targets: [
        .executableTarget(
            name: "Beiral",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/Beiral",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Share menu extension; build.sh places it in Contents/PlugIns.
        .executableTarget(
            name: "BeiralShare",
            path: "Sources/BeiralShare",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "BeiralTests",
            dependencies: ["Beiral"],
            path: "Tests/BeiralTests",
            exclude: ["Fixtures"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
