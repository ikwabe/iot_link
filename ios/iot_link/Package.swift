// swift-tools-version: 5.9
// Swift Package Manager manifest. Keep it in step with ../iot_link.podspec.

import PackageDescription

let package = Package(
    name: "iot_link",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(name: "iot-link", targets: ["iot_link"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        .target(
            name: "iot_link",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework")
            ],
            resources: [
                // Declares that the plugin collects no data and uses no
                // required-reason APIs.
                .process("PrivacyInfo.xcprivacy")
            ],
            linkerSettings: [
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("Network"),
                .linkedFramework("NetworkExtension"),
            ]
        )
    ]
)
