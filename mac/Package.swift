// swift-tools-version: 6.0
// ChessLens for Mac: the big-screen companion of the iPhone app. Build the app with mac/build.sh.
import PackageDescription

let package = Package(
    name: "ChessLensMac",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "ChessLensMac",
            path: "Sources/ChessLensMac"
        )
    ],
    swiftLanguageModes: [.v5]
)
