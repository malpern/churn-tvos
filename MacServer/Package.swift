// swift-tools-version: 6.0
// Churn Server for Mac: Churn's server in a small Linux machine that the app
// runs itself. See README.md in this folder.
import PackageDescription

let package = Package(
    name: "MacServer",
    platforms: [.macOS("26.0")],
    products: [.library(name: "ChurnServerKit", targets: ["ChurnServerKit"])],
    targets: [
        .target(name: "ChurnServerKit"),
        .executableTarget(name: "EngineTrial", dependencies: ["ChurnServerKit"]),
        .testTarget(name: "ChurnServerKitTests", dependencies: ["ChurnServerKit"]),
    ]
)
