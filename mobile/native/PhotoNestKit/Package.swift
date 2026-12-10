// swift-tools-version: 6.2
// PhotoNest iOS 的业务代码（文档 02 第 3 节：Core / Networking / Backup / UI 分包）。
// 不依赖 UIKit/PhotoKit 的部分在 Linux 上也能编译和测试（scripts/test.sh ios），
// App 工程（mobile/ios/Runner.xcodeproj）引用这个包。
import PackageDescription

let package = Package(
    name: "PhotoNestKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PhotoNestCore", targets: ["PhotoNestCore"]),
        .library(name: "PhotoNestAPI", targets: ["PhotoNestAPI"]),
        .library(name: "PhotoNestBackup", targets: ["PhotoNestBackup"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-openapi-runtime", from: "1.8.0"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession", from: "1.1.0"),
        // 本地备份数据库（SQLite）。Linux 上需要 libsqlite3-dev
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
    ],
    targets: [
        // 纯逻辑：本地备份状态机、重试退避、分片调度
        .target(name: "PhotoNestCore"),
        // 由 docs/api/openapi.yaml 生成的接口客户端（scripts/gen-ios-api.sh）
        .target(
            name: "PhotoNestAPI",
            dependencies: [
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ],
            exclude: ["openapi-generator-config.yaml"]
        ),
        // 备份流程中不依赖 PhotoKit 的部分：登录与 Token 刷新、本地备份数据库、备份引擎、上传协调
        .target(
            name: "PhotoNestBackup",
            dependencies: [
                "PhotoNestCore",
                "PhotoNestAPI",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ]
        ),
        .testTarget(name: "PhotoNestCoreTests", dependencies: ["PhotoNestCore"]),
        .testTarget(
            name: "PhotoNestBackupTests",
            dependencies: [
                "PhotoNestBackup",
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
            ]
        ),
        .testTarget(
            name: "PhotoNestAPITests",
            dependencies: [
                "PhotoNestAPI",
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
            ]
        ),
    ]
)
