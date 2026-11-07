// swift-tools-version:5.9
// AnkiKit: Swift access to Anki's Rust backend (rslib), shared by the iOS app
// and its unit tests.
import PackageDescription

#if os(Linux)
// Linux is only used for running the AnkiKit tests against a host build of the
// Rust bridge:  cargo build -p anki_ios_bridge && swift test -Xlinker -L../target/debug
let bridgeTarget: Target = .systemLibrary(name: "AnkiBridgeC", path: "Sources/AnkiBridgeC")
#else
// Built by scripts/build-ios.sh (device + simulator slices).
let bridgeTarget: Target = .binaryTarget(name: "AnkiBridgeC", path: "Frameworks/AnkiBridge.xcframework")
#endif

let package = Package(
    name: "AnkiKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "AnkiKit", targets: ["AnkiKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.28.0"),
    ],
    targets: [
        bridgeTarget,
        .target(
            name: "AnkiKit",
            dependencies: [
                "AnkiBridgeC",
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            linkerSettings: [
                .linkedFramework("Security", .when(platforms: [.iOS, .macOS])),
                .linkedFramework("SystemConfiguration", .when(platforms: [.iOS, .macOS])),
                .linkedFramework("CoreFoundation", .when(platforms: [.iOS, .macOS])),
                .linkedLibrary("iconv", .when(platforms: [.iOS, .macOS])),
                .linkedLibrary("c++", .when(platforms: [.iOS, .macOS])),
                .linkedLibrary("m", .when(platforms: [.linux])),
            ]
        ),
        .testTarget(name: "AnkiKitTests", dependencies: ["AnkiKit"]),
    ]
)
