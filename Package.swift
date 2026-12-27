// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EOSLink",
    platforms: [.iOS(.v17)],
    products: [.library(name: "EOSLink", targets: ["EOSLink"])],
    targets: [.target(name: "EOSLink")],
    swiftLanguageModes: [.v5]
)
