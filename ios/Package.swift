// swift-tools-version: 5.10
import PackageDescription

// Standalone, non-UI tests. The Xcode app itself uses only Apple frameworks.
#if os(Linux)
let packages: [Package.Dependency] = [
    .package(url: "https://github.com/apple/swift-crypto.git", exact: "3.12.3")
]
let crypto: [Target.Dependency] = [.product(name: "Crypto", package: "swift-crypto")]
#else
let packages: [Package.Dependency] = []
let crypto: [Target.Dependency] = []
#endif

let package = Package(
    name: "LumaTVCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    dependencies: packages,
    targets: [
        .target(name: "LumaTV", dependencies: crypto, path: "LumaTV/Core"),
        .testTarget(name: "LumaTVTests", dependencies: ["LumaTV"], path: "LumaTVTests")
    ]
)
