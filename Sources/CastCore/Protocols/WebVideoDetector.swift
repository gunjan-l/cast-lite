import Foundation

/* Non-Chromecast in-app web video detection commented out per single-goal requirement (Chromecast mirroring only)
public enum WebVideoFormat: String, Sendable, Equatable {
    case mp4
    case hls
    case webm
    case other
}

public struct DetectedWebVideo: Identifiable, Sendable, Equatable {
    public var id: String { url.absoluteString }
    public let title: String
    public let url: URL
    public let format: WebVideoFormat

    public init(title: String, url: URL, format: WebVideoFormat) {
        self.title = title
        self.url = url
        self.format = format
    }
}

public final class WebVideoDetector: Sendable {
...
}
*/
