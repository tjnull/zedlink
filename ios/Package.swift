// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ZedLink",
    platforms: [.iOS(.v17)],
    products: [.library(name: "ZedLink", targets: ["ZedLink"])],
    targets: [
        .target(
            name: "ZedLink",
            path: "ZedLink",
            exclude: ["Assets.xcassets", "Resources", "ZedLink.entitlements"]
        )
    ],
    swiftLanguageModes: [.v5]
)
