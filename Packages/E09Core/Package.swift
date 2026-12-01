// swift-tools-version:5.9
//
// E09Core — the platform-neutral part of the E09 Lab research app.
//
// Everything in this package is plain Swift (Foundation + AVFoundation for the Opus wrapper) and has
// NO dependency on CoreBluetooth, NetworkExtension, UIKit or SwiftUI. That is deliberate: it lets the
// whole protocol layer (frame codec, photo reassembly and repair, event decoding, Wi-Fi file-list
// parsing, AI provider routing, Opus decoding) be unit-tested on a Mac with `swift test` in a few
// seconds, without a phone, without the glasses and without code signing.
//
// The iOS app (`E09Lab`, built from `project.yml`) consumes it as a local package.

import PackageDescription

let package = Package(
    name: "E09Core",
    platforms: [
        .iOS("18.0"),   // string form: `.v18` needs swift-tools-version 6.0
        .macOS(.v14),   // only so that `swift test` runs on a Mac / CI runner
    ],
    products: [
        .library(name: "E09Core", targets: ["E09Core"]),
    ],
    dependencies: [
        // Opus decoder for the glasses' microphone stream. Pinned to an exact revision: the upstream
        // package only publishes a `main` branch, and a moving branch would make builds
        // irreproducible. This is the same revision the macOS research tool uses.
        .package(url: "https://github.com/alta/swift-opus.git",
                 revision: "6f3cb6bd3ffed1fe5f06d00a962d5c191a50daf8"),
    ],
    targets: [
        .target(
            name: "E09Core",
            dependencies: [.product(name: "Opus", package: "swift-opus")]
        ),
        .testTarget(
            name: "E09CoreTests",
            dependencies: ["E09Core"]
        ),
    ]
)
