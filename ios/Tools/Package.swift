// swift-tools-version: 6.2
// 开发工具，不是 App 的依赖：从 docs/api/openapi.yaml 生成 PhotoNestAPI 的代码（scripts/gen-ios-api.sh）。
import PackageDescription

let package = Package(
    name: "PhotoNestTools",
    dependencies: [
        .package(url: "https://github.com/apple/swift-openapi-generator", from: "1.10.0"),
    ]
)
