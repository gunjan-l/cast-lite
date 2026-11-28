import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/* Non-Chromecast SSDP discovery transport commented out per single-goal requirement (discover via Chromecast only)
public protocol SSDPTransport: Sendable {
    func bind(port: UInt16) throws -> UInt16
    func sendMulticast(data: Data, toHost: String, port: UInt16) throws
    func receive() throws -> (data: Data, senderIP: String, senderPort: UInt16)?
    func close()
}

public final class DefaultSSDPTransport: SSDPTransport, @unchecked Sendable {
...
}
*/

// Stub protocol for backward compatibility while SSDP is disabled
public protocol SSDPTransport: Sendable {}
public final class DefaultSSDPTransport: SSDPTransport, Sendable {
    public init() {}
    public init(networkHelper: NetworkInterfaceHelper) {}
}
public final class MockSSDPTransport: SSDPTransport, Sendable {
    public init(boundPort: UInt16 = 1900) {}
}

public actor DiscoveryEngine {
    public private(set) var devices: [DiscoveredDevice] = []
    public private(set) var isSearching: Bool = false
    public private(set) var boundPort: UInt16 = 0

    /* Non-Chromecast SSDP search targets commented out per single-goal requirement
    public static let searchTargets: [String] = [
        "ssdp:all",
        "upnp:rootdevice",
        "urn:schemas-upnp-org:device:MediaRenderer:1",
        "roku:ecp"
    ]
    */

    private let offlineTimeout: TimeInterval
    private let probeInterval: TimeInterval
    private let transport: SSDPTransport
    private let bonjourProvider: (any BonjourDiscoveryProviding)?
    private var pruneTask: Task<Void, Never>?
    /* SSDP tasks commented out
    private var listenerTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    */
    private var onDevicesChanged: (@Sendable ([DiscoveredDevice]) -> Void)?
    private var onDiscoveryError: (@Sendable (BonjourDiscoveryError) -> Void)?
    public private(set) var lastDiscoveryError: BonjourDiscoveryError?

    public init(
        offlineTimeout: TimeInterval = 180.0,
        probeInterval: TimeInterval = 4.0,
        transport: SSDPTransport = DefaultSSDPTransport(),
        bonjourProvider: (any BonjourDiscoveryProviding)? = DefaultBonjourDiscoveryProvider()
    ) {
        self.offlineTimeout = offlineTimeout
        self.probeInterval = max(0.1, probeInterval)
        self.transport = transport
        self.bonjourProvider = bonjourProvider
    }

    public func setOnDevicesChanged(_ callback: (@Sendable ([DiscoveredDevice]) -> Void)?) {
        self.onDevicesChanged = callback
    }

    public func setOnDiscoveryError(_ callback: (@Sendable (BonjourDiscoveryError) -> Void)?) {
        self.onDiscoveryError = callback
    }

    public func handleDiscoveryError(_ error: BonjourDiscoveryError) {
        self.lastDiscoveryError = error
        onDiscoveryError?(error)
    }

    public func addOrUpdateDevice(_ device: DiscoveredDevice) {
        // Only discover and register Chromecast devices
        guard device.type == .chromecast else { return }

        if let idx = devices.firstIndex(where: { $0.id == device.id || ($0.ipAddress == device.ipAddress && $0.port == device.port) }) {
            var updated = device
            if !devices[idx].name.isEmpty && devices[idx].name != "Smart TV" && updated.name == "Smart TV" {
                updated.name = devices[idx].name
            }
            devices[idx] = updated
        } else {
            devices.append(device)
        }
        notifyDevicesChanged()
    }

    public func removeDevice(id: String) {
        devices.removeAll(where: { $0.id == id })
        notifyDevicesChanged()
    }

    public func pruneStaleDevices() {
        let now = Date()
        let countBefore = devices.count
        devices.removeAll { device in
            now.timeIntervalSince(device.lastSeen) > offlineTimeout
        }
        if devices.count != countBefore {
            notifyDevicesChanged()
        }
    }

    private func notifyDevicesChanged() {
        let current = self.devices
        onDevicesChanged?(current)
    }

    public func startDiscovery() {
        guard !isSearching else { return }
        isSearching = true

        // Start Bonjour discovery for Chromecast
        bonjourProvider?.startBrowsing(
            onDeviceFound: { [weak self] device in
                Task { [weak self] in
                    await self?.addOrUpdateDevice(device)
                }
            },
            onDeviceRemoved: { [weak self] id in
                Task { [weak self] in
                    await self?.removeDevice(id: id)
                }
            },
            onError: { [weak self] error in
                Task { [weak self] in
                    await self?.handleDiscoveryError(error)
                }
            }
        )

        pruneTask = Task.detached { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self = self, await self.isSearching else { break }
                await self.pruneStaleDevices()
            }
        }

        /* SSDP listener and probe tasks commented out per single-goal requirement (Chromecast only)
        let transport = self.transport
        listenerTask = Task.detached { [weak self] in ... }
        sendAllSSDPMSearches()
        probeTask = Task.detached { [weak self] in ... }
        */
    }

    public func restartDiscovery() {
        stopDiscovery()
        startDiscovery()
    }

    public func stopDiscovery() {
        guard isSearching else { return }
        isSearching = false
        bonjourProvider?.stopBrowsing()
        pruneTask?.cancel()
        pruneTask = nil
        /* SSDP listener and probe cancellation commented out
        listenerTask?.cancel()
        listenerTask = nil
        probeTask?.cancel()
        probeTask = nil
        transport.close()
        */
    }

    public func handleSocketError(_ error: Error) {
        stopDiscovery()
    }

    /* Non-Chromecast SSDP packet processing and M-Search sending commented out per single-goal requirement
    public func processRawSSDPPacket(_ packet: String, senderIP: String) { ... }
    public func sendSSDPMSearch(target: String = "ssdp:all") { ... }
    public func sendAllSSDPMSearches() { ... }
    */
}
