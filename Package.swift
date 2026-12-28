// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "Imo",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "ImoCore", targets: ["ImoCore"]),
        .executable(name: "Imo", targets: ["Imo"]),
        .executable(name: "ImoCtl", targets: ["ImoCtl"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/azooKey/AzooKeyKanaKanjiConverter",
            .upToNextMinor(from: "0.11.2"),
            traits: ["Zenzai"]
        ),
        // SwiftPM 6.2 prunes trait-conditioned transitive packages unless anchored in the root graph.
        .package(
            url: "https://github.com/ensan-hcl/SwiftyMarisa",
            from: "0.0.1"
        ),
    ],
    targets: [
        .target(
            name: "ImoCore",
            dependencies: [
                .product(
                    name: "KanaKanjiConverterModuleWithDefaultDictionary",
                    package: "AzooKeyKanaKanjiConverter"
                ),
                .product(name: "SwiftyMarisa", package: "SwiftyMarisa"),
            ],
            swiftSettings: [
                .interoperabilityMode(.Cxx),
            ]
        ),
        .executableTarget(
            name: "Imo",
            dependencies: ["ImoCore"],
            swiftSettings: [
                .interoperabilityMode(.Cxx),
            ],
            linkerSettings: [
                .linkedFramework("Cocoa"),
                .linkedFramework("InputMethodKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices"),
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .executableTarget(
            name: "ImoCtl",
            dependencies: ["ImoCore"],
            swiftSettings: [
                .interoperabilityMode(.Cxx),
            ],
            linkerSettings: [
                .linkedFramework("Cocoa"),
                .linkedFramework("InputMethodKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices"),
                .unsafeFlags([
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Imo.app/Contents/Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Applications/Imo.app/Contents/Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../share/imo/bundle/Contents/Frameworks",
                ]),
            ]
        ),
        .testTarget(
            name: "ImoCoreTests",
            dependencies: ["ImoCore"],
            swiftSettings: [
                .interoperabilityMode(.Cxx),
            ]
        ),
    ]
)
