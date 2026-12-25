// swift-tools-version: 5.8
// The swift-tools-version declares the minimum version of Swift required to build this package.

// Vendored by GitApps (lhjyxy99) from https://github.com/claration/zsign
// package branch @ c4ba9da4283031c07efa03bce42c4b8602d22e73 (MIT, see LICENSE).
// Only change vs upstream: the OpenSSL dependency. Upstream depends on
// krzyzanowskim/OpenSSL (from 3.3.3001), whose binary target is named
// "OpenSSL"; RemotePairingKit (pulled in via minimuxer/DeviceGateway)
// declares its own "OpenSSL" binary target wrapping the same upstream
// OpenSSL.xcframework, and SwiftPM rejects two packages declaring a
// target with the same name. So this vendored copy consumes
// RemotePairingKit's OpenSSL product instead, leaving exactly one
// OpenSSL target in the graph. Sources under src/ and swift/ unmodified;
// build/ and test/ not vendored.
import PackageDescription

let package = Package(
    name: "Zsign",
	platforms: [
		.iOS(.v15), // GitApps vendored change (lhjyxy99): raised from .v12 to .v15; shared OpenSSL product requires iOS 14+, app minimum is iOS 15
		.macOS(.v10_15),
		.tvOS(.v12),
		.watchOS(.v8),
		.custom("xros", versionString: "1.3")
	],
	products: [
		.library(
			name: "zsignc",
			targets: ["ZsignC"]
		),
		.library(
			name: "Zsign",
			targets: ["Zsign"]
		),
	],
	dependencies: [
		.package(url: "https://github.com/mahee96/RemotePairingKit.git", branch: "main")
	],
	targets: [
		.target(
			name: "ZsignC",
			dependencies: [
				.product(name: "OpenSSL", package: "RemotePairingKit")
			],
			path: ".",
			exclude: [
				"src/common/archive.cpp",
				"src/zsign.cpp"
			],
			sources: [
				"src/archo.cpp",
				"src/bundle.cpp",
				"src/macho.cpp",
				"src/openssl.cpp",
				"swift/utils.mm",
				"src/signing.cpp",
				"swift/zsign.mm",
				"src/common/base64.cpp",
				"src/common/fs.cpp",
				"src/common/json.cpp",
				"src/common/log.cpp",
				"src/common/sha.cpp",
				"src/common/timer.cpp",
				"src/common/util.cpp"
			],
			publicHeadersPath: "src/include",
			cxxSettings: [
				.headerSearchPath("src"),
				.headerSearchPath("src/common"),
				.unsafeFlags(["-std=c++17"])
			],
			linkerSettings: [
				.linkedFramework("OpenSSL"),
			]
		),
		.target(
			name: "Zsign",
			dependencies: [
				"ZsignC"
			],
			path: "swift",
			sources: [
				"zsign.swift"
			]
		)
	]
)
