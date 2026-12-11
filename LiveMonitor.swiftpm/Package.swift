// swift-tools-version: 5.9

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "LiveMonitor",
    platforms: [
        .iOS("17.0")
    ],
    products: [
        .iOSApplication(
            name: "LiveMonitor",
            targets: ["AppModule"],
            bundleIdentifier: "com.subhanmahmood.LiveMonitor",
            teamIdentifier: "WCR9K23Q8Y",
            displayVersion: "1.0",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .camera),
            accentColor: .presetColor(.orange),
            supportedDeviceFamilies: [
                .pad
            ],
            supportedInterfaceOrientations: [
                .landscapeRight,
                .landscapeLeft,
                .portrait,
                .portraitUpsideDown(.when(deviceFamilies: [.pad]))
            ],
            capabilities: [
                .camera(purposeString: "LiveMonitor reads the HDMI capture card to show your camera's live picture.")
            ],
            appCategory: .photography
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            path: "."
        )
    ]
)
