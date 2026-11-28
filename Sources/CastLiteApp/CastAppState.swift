#if canImport(SwiftUI) && canImport(Combine)
import SwiftUI
import Combine
import CastCore

@MainActor
public final class CastAppState: ObservableObject {
    public let coordinator: CastSessionCoordinator
    public let networkHelper: NetworkInterfaceHelper
    public let discoveryEngine: DiscoveryEngine
    /* StoreKit 2 SubscriptionManager commented out per single-goal requirement (Chromecast screen mirror only)
    public let subscriptionManager: SubscriptionManager
    */

    private var selection = DeviceSelection()
    private var selectionController: DeviceSelectionController?

    @Published public var connectionState: CastConnectionState = .disconnected
    @Published public var selectedDevice: DiscoveredDevice? = nil
    @Published public var isStreaming: Bool = false
    @Published public var streamURL: String = ""
    @Published public var viewerURL: String = ""
    @Published public var isPlaying: Bool = false
    @Published public var playbackPosition: Double = 0.0
    @Published public var currentVolume: Double = 80.0
    @Published public var errorMessage: String? = nil
    @Published public var discoveredDevices: [DiscoveredDevice] = []
    @Published public var isScanning: Bool = false
    @Published public var isReconnecting: Bool = false
    @Published public var localNetworkPermissionDenied: Bool = false
    @Published public var mirrorQuality: MirrorQuality = .high

    public let appGroupDefaults: UserDefaults?

    public init(
        coordinator: CastSessionCoordinator = CastSessionCoordinator(),
        networkHelper: NetworkInterfaceHelper = NetworkInterfaceHelper(),
        discoveryEngine: DiscoveryEngine = DiscoveryEngine(),
        appGroupDefaults: UserDefaults? = AppGroupHandoff.appGroupDefaults()
    ) {
        self.coordinator = coordinator
        self.networkHelper = networkHelper
        self.discoveryEngine = discoveryEngine
        self.appGroupDefaults = appGroupDefaults
        self.selectionController = DeviceSelectionController { [weak self] device in
            await self?.applySelection(device)
        }

        setupStateObserver()
        syncHandoffToAppGroup()
    }

    private func setupStateObserver() {
        Task {
            await coordinator.setOnConnectionStateChanged { [weak self] newState in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.connectionState = newState
                    self.isStreaming = (newState == .streaming)
                    if case .error(let msg) = newState {
                        self.errorMessage = msg
                    }
                    await self.syncCoordinatorProperties()
                }
            }
        }
    }

    public func syncCoordinatorProperties() async {
        let isPlay = await coordinator.isPlaying
        let pos = await coordinator.currentPositionSeconds
        let vol = await coordinator.currentVolume
        let dev = await coordinator.selectedDevice
        let err = await coordinator.errorMessage
        let isRecon = await coordinator.isReconnecting
        let mediaURL = await coordinator.currentMediaURL
        let resolvedViewerURL = await coordinator.currentViewerURL

        self.isPlaying = isPlay
        self.playbackPosition = pos
        self.currentVolume = vol * 100.0
        self.selectedDevice = dev
        // Errors are cleared only by the event that resolves them (a successful connect), never by a sync.
        if let err { self.errorMessage = err }
        self.isReconnecting = isRecon
        if let mediaURL = mediaURL, !mediaURL.isEmpty {
            self.streamURL = mediaURL
        }
        if let resolvedViewerURL = resolvedViewerURL, !resolvedViewerURL.isEmpty {
            self.viewerURL = resolvedViewerURL
        } else if let mediaURL = mediaURL, !mediaURL.isEmpty {
            if mediaURL.hasSuffix("/stream.m3u8") {
                self.viewerURL = mediaURL.replacingOccurrences(of: "/stream.m3u8", with: "/view")
            } else if mediaURL.hasSuffix("/playlist.m3u8") {
                self.viewerURL = mediaURL.replacingOccurrences(of: "/playlist.m3u8", with: "/view")
            }
        } else if !self.isStreaming {
            self.viewerURL = ""
        }
    }

    public func selectDevice(_ device: DiscoveredDevice?) {
        // Selecting only records the choice; mirroring starts with the broadcast button.
        guard selection.select(device) == .changed else { return }
        self.selectedDevice = selection.device
        selectionController?.select(device)
        syncHandoffToAppGroup()
    }

    public func setMirrorQuality(_ quality: MirrorQuality) {
        guard mirrorQuality != quality else { return }
        self.mirrorQuality = quality
        syncHandoffToAppGroup()
    }

    public func syncHandoffToAppGroup() {
        guard let defaults = appGroupDefaults else { return }
        let handoffSelection: MirrorHandoff.Selection = selectedDevice.map { .device($0) } ?? .noneSelected
        let handoff = MirrorHandoff(selection: handoffSelection, quality: mirrorQuality)
        AppGroupHandoff.writeHandoff(handoff, to: defaults)
    }

    private func applySelection(_ device: DiscoveredDevice?) async {
        await coordinator.selectDevice(device)
        if !Task.isCancelled {
            await syncCoordinatorProperties()
        }
    }

    public func connect(to device: DiscoveredDevice) {
        Task {
            do {
                try await coordinator.connect(to: device)
                self.errorMessage = nil
                await syncCoordinatorProperties()
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    /* Non-screen-mirror media casting & playback controls commented out per single-goal requirement (Chromecast screen mirror only)
    public func castMedia(name: String, url: String) async throws { ... }
    public func play() { ... }
    public func pause() { ... }
    public func togglePlayPause() { ... }
    public func seek(seconds: Double) { ... }
    public func setVolume(sliderValue: Double) { ... }
    public func stopPlayback() { ... }
    */

    public func startDiscovery() {
        Task {
            await discoveryEngine.setOnDevicesChanged { [weak self] devs in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.discoveredDevices = devs
                    if !devs.isEmpty, let err = self.errorMessage, err.hasPrefix("Discovery failed") {
                        self.errorMessage = nil
                    }
                }
            }
            await discoveryEngine.setOnDiscoveryError { [weak self] error in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    if case .permissionDenied = error {
                        self.localNetworkPermissionDenied = true
                    }
                    self.errorMessage = error.guidance
                }
            }
            await discoveryEngine.startDiscovery()
            let devs = await discoveryEngine.devices
            self.discoveredDevices = devs
        }
    }

    public func refreshDevices() {
        self.isScanning = true
        if let err = self.errorMessage, err.hasPrefix("Discovery failed") {
            self.errorMessage = nil
        }
        Task {
            defer { self.isScanning = false }
            await discoveryEngine.setOnDevicesChanged { [weak self] devs in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.discoveredDevices = devs
                    if !devs.isEmpty, let err = self.errorMessage, err.hasPrefix("Discovery failed") {
                        self.errorMessage = nil
                    }
                }
            }
            await discoveryEngine.setOnDiscoveryError { [weak self] error in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    if case .permissionDenied = error {
                        self.localNetworkPermissionDenied = true
                    }
                    self.errorMessage = error.guidance
                }
            }
            await discoveryEngine.restartDiscovery()
            // await discoveryEngine.sendAllSSDPMSearches() // SSDP commented out
            let devs = await discoveryEngine.devices
            self.discoveredDevices = devs
        }
    }
}
#endif
