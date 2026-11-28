@preconcurrency import Foundation

public enum DeviceType: Hashable, Sendable, Equatable, Codable {
    case chromecast
    /* Non-Chromecast device types commented out per single-goal requirement:
    case roku
    case dlna(brand: String)
    case web
    */

    public var displayName: String {
        switch self {
        case .chromecast:
            return "Chromecast"
        /* Non-Chromecast device display names commented out
        case .roku:
            return "Roku"
        case .dlna(let brand):
            return "\(brand) (DLNA)"
        case .web:
            return "Web Browser"
        */
        }
    }

    public var systemIcon: String {
        switch self {
        case .chromecast:
            return "tv"
        /* Non-Chromecast system icons commented out
        case .roku:
            return "play.tv"
        case .dlna:
            return "tv.fill"
        case .web:
            return "globe"
        */
        }
    }
}

public struct DiscoveredDevice: Identifiable, Hashable, Sendable, Equatable, Codable {
    public let id: String
    public var name: String
    public let type: DeviceType
    public let ipAddress: String
    public let port: UInt16
    public let locationURL: URL?
    public var lastSeen: Date

    public init(
        id: String,
        name: String,
        type: DeviceType,
        ipAddress: String,
        port: UInt16,
        locationURL: URL? = nil,
        lastSeen: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.ipAddress = ipAddress
        self.port = port
        self.locationURL = locationURL
        self.lastSeen = lastSeen
    }

    public static func == (lhs: DiscoveredDevice, rhs: DiscoveredDevice) -> Bool {
        lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    public var formattedHost: String {
        (ipAddress.contains(":") && !ipAddress.hasPrefix("[")) ? "[\(ipAddress)]" : ipAddress
    }

    /* Non-Chromecast URLs commented out
    public var controlURL: URL? {
        return URL(string: "http://\(formattedHost):\(port)/upnp/control/AVTransport1")
    }

    public func ecpURL(path: String) -> URL? {
        let cleanPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return URL(string: "http://\(formattedHost):\(port)/\(cleanPath)")
    }
    */
}
