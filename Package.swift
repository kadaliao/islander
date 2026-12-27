// swift-tools-version: 5.9
import PackageDescription

// 给其他 App 用的客户端库：往岛民的灵动岛上放实时活动。
// 岛民 App 本身用 project.yml（XcodeGen）构建，不走这个文件。
let package = Package(
    name: "IslanderKit",
    platforms: [.macOS(.v12)],
    products: [
        .library(name: "IslanderKit", targets: ["IslanderKit"]),
    ],
    targets: [
        .target(name: "IslanderKit", path: "Sources/IslanderKit"),
    ]
)
