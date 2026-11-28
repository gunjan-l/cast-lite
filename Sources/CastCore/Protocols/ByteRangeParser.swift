import Foundation

/* Non-Chromecast byte range parser for camera roll media seeking commented out per single-goal requirement
public struct ByteRange: Sendable, Equatable {
    public let start: Int
    public let end: Int

    public var length: Int {
        return end - start + 1
    }

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }

    public func contentRangeHeader(total: Int) -> String {
        return "bytes \(start)-\(end)/\(total)"
    }
}

public enum ByteRangeParser {
    public static func parse(header: String, totalSize: Int) -> ByteRange? { ... }
}
*/
