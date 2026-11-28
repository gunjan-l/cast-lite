import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(Network)
import Network
#endif

public enum BonjourDiscoveryError: Error, Equatable, Sendable {
    case permissionDenied(String)
    case browserFailed(String)

    public var guidance: String {
        switch self {
        case .permissionDenied:
            return "Local Network access is off. Turn it on for Cast-Lite in Settings > Privacy & Security > Local Network."
        case .browserFailed(let message):
            return "Discovery failed: \(message)"
        }
    }
}

public enum BonjourErrorClassifier {
    public static func isDefunctConnection(errorDescription: String) -> Bool {
        return errorDescription.contains("-65569") || errorDescription.contains("DefunctConnection")
    }

    public static func isPermissionDenied(errorDescription: String) -> Bool {
        return errorDescription.contains("EPERM") || errorDescription.contains("EACCES") || errorDescription.contains("Permission denied")
    }
}

public final class BonjourDeduplicator: @unchecked Sendable {
    private let lock = NSLock()
    private var deviceIDsByKey: [String: String] = [:]
    private var activeKeysByDeviceID: [String: Set<String>] = [:]
    private var devicesByID: [String: DiscoveredDevice] = [:]

    public init() {}

    public func addOrUpdate(key: String, device: DiscoveredDevice) -> (device: DiscoveredDevice, isNew: Bool) {
        lock.lock()
        defer { lock.unlock() }

        let deviceID = device.id
        deviceIDsByKey[key] = deviceID
        activeKeysByDeviceID[deviceID, default: []].insert(key)

        let isNew = (devicesByID[deviceID] == nil)
        devicesByID[deviceID] = device
        return (device, isNew)
    }

    public func remove(key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }

        guard let deviceID = deviceIDsByKey.removeValue(forKey: key) else {
            return nil
        }

        var activeKeys = activeKeysByDeviceID[deviceID] ?? []
        activeKeys.remove(key)
        if activeKeys.isEmpty {
            activeKeysByDeviceID.removeValue(forKey: deviceID)
            devicesByID.removeValue(forKey: deviceID)
            return deviceID
        } else {
            activeKeysByDeviceID[deviceID] = activeKeys
            return nil
        }
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        deviceIDsByKey.removeAll()
        activeKeysByDeviceID.removeAll()
        devicesByID.removeAll()
    }

    public var activeDeviceCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return devicesByID.count
    }

    public var activeDevices: [DiscoveredDevice] {
        lock.lock()
        defer { lock.unlock() }
        return Array(devicesByID.values)
    }
}

public protocol BonjourDiscoveryProviding: Sendable {
    func startBrowsing(
        onDeviceFound: @escaping @Sendable (DiscoveredDevice) -> Void,
        onDeviceRemoved: @escaping @Sendable (String) -> Void,
        onError: (@Sendable (BonjourDiscoveryError) -> Void)?
    )
    func stopBrowsing()
}

public extension BonjourDiscoveryProviding {
    func startBrowsing(
        onDeviceFound: @escaping @Sendable (DiscoveredDevice) -> Void,
        onDeviceRemoved: @escaping @Sendable (String) -> Void
    ) {
        startBrowsing(onDeviceFound: onDeviceFound, onDeviceRemoved: onDeviceRemoved, onError: nil)
    }
}

public final class MockBonjourDiscoveryProvider: BonjourDiscoveryProviding, @unchecked Sendable {
    private let lock = NSLock()
    public private(set) var isBrowsing = false
    public var onDeviceFound: (@Sendable (DiscoveredDevice) -> Void)?
    public var onDeviceRemoved: (@Sendable (String) -> Void)?
    public var onError: (@Sendable (BonjourDiscoveryError) -> Void)?

    public init() {}

    public func startBrowsing(
        onDeviceFound: @escaping @Sendable (DiscoveredDevice) -> Void,
        onDeviceRemoved: @escaping @Sendable (String) -> Void,
        onError: (@Sendable (BonjourDiscoveryError) -> Void)? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        isBrowsing = true
        self.onDeviceFound = onDeviceFound
        self.onDeviceRemoved = onDeviceRemoved
        self.onError = onError
    }

    public func stopBrowsing() {
        lock.lock()
        defer { lock.unlock() }
        isBrowsing = false
        onDeviceFound = nil
        onDeviceRemoved = nil
        onError = nil
    }

    public func simulateDeviceRemoved(id: String) {
        lock.lock()
        let callback = onDeviceRemoved
        lock.unlock()
        callback?(id)
    }

    public func simulateDeviceFound(_ device: DiscoveredDevice) {
        lock.lock()
        let callback = onDeviceFound
        lock.unlock()
        callback?(device)
    }

    public func simulateError(_ error: BonjourDiscoveryError) {
        lock.lock()
        let callback = onError
        lock.unlock()
        callback?(error)
    }
}

#if canImport(Network)
public final class DefaultBonjourDiscoveryProvider: BonjourDiscoveryProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "com.castlite.bonjour.discovery", qos: .userInitiated)
    private var onDeviceFoundHandler: (@Sendable (DiscoveredDevice) -> Void)?
    private var onDeviceRemovedHandler: (@Sendable (String) -> Void)?
    private var onErrorHandler: (@Sendable (BonjourDiscoveryError) -> Void)?
    private let deduplicator = BonjourDeduplicator()
    private var resolvingConnections: [String: NWConnection] = [:]
    private var isBrowsing: Bool = false
    private var restartWorkItem: DispatchWorkItem?

    public init() {}

    public func startBrowsing(
        onDeviceFound: @escaping @Sendable (DiscoveredDevice) -> Void,
        onDeviceRemoved: @escaping @Sendable (String) -> Void,
        onError: (@Sendable (BonjourDiscoveryError) -> Void)? = nil
    ) {
        lock.lock()
        self.isBrowsing = true
        self.restartWorkItem?.cancel()
        self.restartWorkItem = nil
        self.onDeviceFoundHandler = onDeviceFound
        self.onDeviceRemovedHandler = onDeviceRemoved
        self.onErrorHandler = onError
        self.deduplicator.reset()
        let oldConnections = self.resolvingConnections
        self.resolvingConnections.removeAll()
        let oldBrowser = self.browser
        self.browser = nil
        lock.unlock()

        for conn in oldConnections.values {
            conn.cancel()
        }
        oldBrowser?.cancel()

        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjour(type: "_googlecast._tcp", domain: nil)
        let newBrowser = NWBrowser(for: descriptor, using: parameters)

        newBrowser.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .setup:
                break
            case .ready:
                break
            case .failed(let error):
                let isDefunct: Bool
                if case .dns(let code) = error, code == -65569 {
                    isDefunct = true
                } else if BonjourErrorClassifier.isDefunctConnection(errorDescription: error.localizedDescription) {
                    isDefunct = true
                } else {
                    isDefunct = false
                }

                if isDefunct {
                    self.lock.lock()
                    guard self.isBrowsing else {
                        self.lock.unlock()
                        return
                    }
                    let onFound = self.onDeviceFoundHandler
                    let onRemoved = self.onDeviceRemovedHandler
                    let onError = self.onErrorHandler
                    self.lock.unlock()

                    newBrowser.cancel()

                    let workItem = DispatchWorkItem { [weak self] in
                        guard let self = self else { return }
                        self.lock.lock()
                        let stillBrowsing = self.isBrowsing
                        self.lock.unlock()
                        if stillBrowsing, let onFound = onFound, let onRemoved = onRemoved {
                            self.startBrowsing(onDeviceFound: onFound, onDeviceRemoved: onRemoved, onError: onError)
                        }
                    }

                    self.lock.lock()
                    self.restartWorkItem?.cancel()
                    self.restartWorkItem = workItem
                    self.lock.unlock()

                    self.queue.asyncAfter(deadline: .now() + 1.0, execute: workItem)
                    return
                }

                let bonjourError: BonjourDiscoveryError
                if case .posix(let code) = error, code == .EPERM || code == .EACCES {
                    bonjourError = .permissionDenied("Local network access denied: \(error.localizedDescription)")
                } else if BonjourErrorClassifier.isPermissionDenied(errorDescription: error.localizedDescription) {
                    bonjourError = .permissionDenied("Local network access denied: \(error.localizedDescription)")
                } else {
                    bonjourError = .browserFailed(error.localizedDescription)
                }
                self.lock.lock()
                let errCallback = self.onErrorHandler
                self.lock.unlock()
                errCallback?(bonjourError)
            case .waiting(let error):
                let bonjourError = BonjourDiscoveryError.permissionDenied("Local network permission required: \(error.localizedDescription)")
                self.lock.lock()
                let errCallback = self.onErrorHandler
                self.lock.unlock()
                errCallback?(bonjourError)
            case .cancelled:
                break
            @unknown default:
                break
            }
        }

        newBrowser.browseResultsChangedHandler = { [weak self] results, changes in
            guard let self = self else { return }
            self.handleBrowseChanges(results: results, changes: changes)
        }

        self.lock.lock()
        self.browser = newBrowser
        self.lock.unlock()

        newBrowser.start(queue: queue)
    }

    public func stopBrowsing() {
        lock.lock()
        self.isBrowsing = false
        self.restartWorkItem?.cancel()
        self.restartWorkItem = nil
        let oldBrowser = self.browser
        self.browser = nil
        self.onDeviceFoundHandler = nil
        self.onDeviceRemovedHandler = nil
        self.onErrorHandler = nil
        self.deduplicator.reset()
        let oldConnections = self.resolvingConnections
        self.resolvingConnections.removeAll()
        lock.unlock()

        for conn in oldConnections.values {
            conn.cancel()
        }
        oldBrowser?.cancel()
    }

    private func handleBrowseChanges(results: Set<NWBrowser.Result>, changes: Set<NWBrowser.Result.Change>) {
        for change in changes {
            switch change {
            case .added(let result):
                resolveAndAddResult(result)
            case .removed(let result):
                let endpointKey = result.endpoint.debugDescription
                lock.lock()
                let pendingConn = resolvingConnections.removeValue(forKey: endpointKey)
                lock.unlock()
                pendingConn?.cancel()

                if let removedID = deduplicator.remove(key: endpointKey) {
                    lock.lock()
                    let removeCallback = onDeviceRemovedHandler
                    lock.unlock()
                    removeCallback?(removedID)
                }
            case .changed(old: _, new: let newResult, flags: _):
                resolveAndAddResult(newResult)
            case .identical:
                break
            @unknown default:
                break
            }
        }
    }

    private func resolveAndAddResult(_ result: NWBrowser.Result) {
        let endpoint = result.endpoint
        let endpointKey = endpoint.debugDescription

        var serviceName = ""
        if case let .service(name, _, _, _) = endpoint {
            serviceName = name
        }

        var txtDict: [String: String] = [:]
        if case let .bonjour(txtRecord) = result.metadata {
            txtDict = txtRecord.dictionary
        }

        var friendlyName = serviceName
        if let fn = txtDict["fn"], !fn.isEmpty {
            friendlyName = fn
        } else if let md = txtDict["md"], !md.isEmpty {
            friendlyName = md
        }
        if friendlyName.isEmpty {
            friendlyName = "Chromecast"
        }

        let rawDeviceID = txtDict["id"] ?? (!serviceName.isEmpty ? serviceName : endpointKey)
        let deviceID = rawDeviceID.hasPrefix("chromecast-") ? rawDeviceID : "chromecast-\(rawDeviceID)"

        if case let .hostPort(host, port) = endpoint {
            var ipString = "\(host)"
            if let percentIdx = ipString.firstIndex(of: "%") {
                ipString = String(ipString[..<percentIdx])
            }
            registerDevice(
                key: endpointKey,
                deviceID: deviceID,
                friendlyName: friendlyName,
                ipAddress: ipString,
                port: port.rawValue
            )
            return
        }

        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(
            tlsOptions.securityProtocolOptions,
            { (_, _, completionHandler) in
                completionHandler(true)
            },
            queue
        )
        let parameters = NWParameters(tls: tlsOptions)
        parameters.includePeerToPeer = true

        let connection = NWConnection(to: endpoint, using: parameters)
        lock.lock()
        resolvingConnections[endpointKey] = connection
        lock.unlock()

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self = self, let connection = connection else { return }
            switch state {
            case .ready:
                if let remoteEndpoint = connection.currentPath?.remoteEndpoint,
                   case let .hostPort(host, port) = remoteEndpoint {
                    var ipString = "\(host)"
                    if let percentIdx = ipString.firstIndex(of: "%") {
                        ipString = String(ipString[..<percentIdx])
                    }
                    self.registerDevice(
                        key: endpointKey,
                        deviceID: deviceID,
                        friendlyName: friendlyName,
                        ipAddress: ipString,
                        port: port.rawValue
                    )
                }
                self.lock.lock()
                self.resolvingConnections.removeValue(forKey: endpointKey)
                self.lock.unlock()
                connection.cancel()
            case .failed, .cancelled:
                self.lock.lock()
                self.resolvingConnections.removeValue(forKey: endpointKey)
                self.lock.unlock()
            case .waiting:
                break
            default:
                break
            }
        }

        connection.start(queue: queue)

        queue.asyncAfter(deadline: .now() + 5.0) { [weak self, weak connection] in
            guard let self = self, let connection = connection else { return }
            self.lock.lock()
            let conn = self.resolvingConnections.removeValue(forKey: endpointKey)
            self.lock.unlock()
            conn?.cancel()
        }
    }

    private func registerDevice(
        key: String,
        deviceID: String,
        friendlyName: String,
        ipAddress: String,
        port: UInt16
    ) {
        let device = DiscoveredDevice(
            id: deviceID,
            name: friendlyName,
            type: .chromecast,
            ipAddress: ipAddress,
            port: port,
            locationURL: nil,
            lastSeen: Date()
        )
        let (addedDevice, _) = deduplicator.addOrUpdate(key: key, device: device)
        lock.lock()
        let callback = onDeviceFoundHandler
        lock.unlock()
        callback?(addedDevice)
    }
}
#else
public final class DefaultBonjourDiscoveryProvider: BonjourDiscoveryProviding, @unchecked Sendable {
    public init() {}
    public func startBrowsing(
        onDeviceFound: @escaping @Sendable (DiscoveredDevice) -> Void,
        onDeviceRemoved: @escaping @Sendable (String) -> Void,
        onError: (@Sendable (BonjourDiscoveryError) -> Void)? = nil
    ) {}
    public func stopBrowsing() {}
}
#endif
