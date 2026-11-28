import Foundation

public enum CastTransportError: Error, Equatable, Sendable {
    case notConnected
    case alreadyConnected
    case connectionFailed(String)
    case sendFailed(String)
    case cancelled
    /// The transport cannot proceed (NWConnection `.waiting`), e.g. Local Network permission denied.
    case waiting(String)
    /// Connection failed to establish within the connect timeout (8 seconds).
    case connectTimeout
    /// Port 8009 is refused or unreachable (non-Chromecast device or closed port).
    case deviceDoesNotSupportCast
}

extension CastTransportError {
    public static func isDeviceDoesNotSupportCast(description: String) -> Bool {
        let lower = description.lowercased()
        return lower.contains("refused") ||
               lower.contains("unreachable") ||
               lower.contains("no route to host") ||
               lower.contains("host is down") ||
               lower.contains("network is down") ||
               lower.contains("econnrefused") ||
               lower.contains("ehostunreach") ||
               lower.contains("enetunreach") ||
               lower.contains("ehostdown")
    }
}

public protocol CastTransport: Sendable {
    var isConnected: Bool { get async }
    func connect(host: String, port: UInt16) async throws
    func send(data: Data) async throws
    func receiveStream() -> AsyncThrowingStream<Data, Error>
    func close() async
}

