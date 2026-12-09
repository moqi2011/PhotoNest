import Foundation
public import OpenAPIRuntime

/// 服务端（DRF）的时间格式：ISO 8601，带微秒（`2026-12-11T17:05:29.496876Z`）；
/// 微秒恰好为 0 时省略小数部分。生成的客户端默认只认不带小数的格式，这里两种都接受。
public struct PhotoNestDateTranscoder: DateTranscoder {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let whole = Date.ISO8601FormatStyle()

    public init() {}

    public func encode(_ date: Date) throws -> String {
        Self.fractional.format(date)
    }

    public func decode(_ string: String) throws -> Date {
        if let date = try? Self.fractional.parse(string) { return date }
        if let date = try? Self.whole.parse(string) { return date }
        throw DecodingError.dataCorrupted(
            .init(codingPath: [], debugDescription: "不是 ISO 8601 时间：\(string)"))
    }
}

extension Configuration {
    /// 连接 PhotoNest 服务端时用的配置
    public static var photoNest: Configuration {
        Configuration(dateTranscoder: PhotoNestDateTranscoder())
    }
}
