// swift-tools-version: 6.3

import PackageDescription

let package = Package(
    name: "AddressGeocoder",
    platforms: [
        .iOS(.v26),
    ],
    products: [
        .library(name: "AddressGeocoder", targets: ["AddressGeocoder"]),
    ],
    targets: [
        .target(name: "AddressGeocoder"),
        .testTarget(name: "AddressGeocoderTests", dependencies: ["AddressGeocoder"]),
    ],
    swiftLanguageModes: [.v6]
)
