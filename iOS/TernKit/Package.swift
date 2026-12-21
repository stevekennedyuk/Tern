// swift-tools-version:5.9
//
// TernKit — the platform-neutral core of Tern (SSH transport, key handling,
// host/known-host models) plus TernTerminal, the UIKit terminal layer.
//
// The core deliberately has no UI dependencies so it can be unit-tested on
// Linux and so its behaviour can be mirrored one-to-one by the Android port
// (see /docs/ARCHITECTURE.md).

import PackageDescription

let package = Package(
    name: "TernKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TernKit", targets: ["TernKit"]),
        .library(name: "TernTerminal", targets: ["TernTerminal"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.65.0"),
        .package(url: "https://github.com/apple/swift-nio-ssh.git", from: "0.9.0"),
        .package(url: "https://github.com/apple/swift-nio-transport-services.git", from: "1.20.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0"),
    ],
    targets: [
        // OpenSSH's bcrypt_pbkdf, for passphrase-protected keys (see Sources/CBcryptPBKDF/README.md).
        .target(name: "CBcryptPBKDF"),
        .target(
            name: "TernKit",
            dependencies: [
                "CBcryptPBKDF",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOTransportServices", package: "swift-nio-transport-services"),
                // CryptoKit is used on Apple platforms; swift-crypto stands in on Linux (tests/CI only).
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
                // AES-CTR for encrypted keys on Linux (Apple platforms use CommonCrypto).
                .product(name: "_CryptoExtras", package: "swift-crypto", condition: .when(platforms: [.linux])),
            ]
        ),
        .target(
            name: "TernTerminal",
            dependencies: [
                "TernKit",
                .product(name: "SwiftTerm", package: "SwiftTerm", condition: .when(platforms: [.iOS, .macCatalyst, .visionOS])),
            ]
        ),
        .testTarget(name: "TernKitTests", dependencies: ["TernKit"]),
    ]
)
