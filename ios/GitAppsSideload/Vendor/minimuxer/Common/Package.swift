// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MinimuxerCommon",
    platforms: [
        .iOS(.v15), // GitApps vendored change (lhjyxy99): raised from .v14 to .v15 to match app minimum iOS 15 and shared OpenSSL product requirement (iOS 14+)
        .macOS(.v11),
        .tvOS(.v14)
    ],
    products: [
        .library(
            name: "MinimuxerCommon",
            targets: ["MinimuxerCommon"]
        )
    ],
    targets: [
        .target(
            name: "MinimuxerCommon",
            path: ".",
            sources: [
                "FFIDispatcher.swift",
                "MinimuxerCommonLogging.swift",
                "MinimuxerConstants.swift",
                "NetworkUtils.swift",
                "ConcurrencyUtils.swift",
                "PairingFile.swift",
                "PairingProtocol.swift",
                "TCPAcceptor.swift"
            ]
        )
    ]
)
