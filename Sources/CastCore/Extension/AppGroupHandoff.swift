import Foundation

/// Coordinates cross-process handoff between the containing app and the ReplayKit Broadcast Extension
/// using App Group UserDefaults, with support for AltStore/SideStore `ALTAppGroups` fallback.
public enum AppGroupHandoff {
    public static let defaultAppGroupID: String = "group.com.castlite"

    public static let keyTargetType = "castlite.handoff.targetType"
    public static let keyTargetDevice = "castlite.handoff.targetDevice"
    public static let keyQuality = "castlite.handoff.quality"

    /// Resolves the App Group identifier, checking `ALTAppGroups` in Info.plist first
    /// for AltStore/SideStore compatibility before falling back to the default identifier.
    public static func resolveAppGroupID(
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        defaultID: String = defaultAppGroupID
    ) -> String {
        guard let info = infoDictionary, let altGroups = info["ALTAppGroups"] else {
            return defaultID
        }

        if let array = altGroups as? [String], let first = array.first, !first.isEmpty {
            return first
        }

        if let string = altGroups as? String, !string.isEmpty {
            return string
        }

        return defaultID
    }

    /// Resolves the current App Group ID based on the main bundle's Info.plist.
    public static var currentAppGroupID: String {
        resolveAppGroupID(infoDictionary: Bundle.main.infoDictionary)
    }

    /// Returns the shared App Group UserDefaults suite, if accessible.
    public static func appGroupDefaults(appGroupID: String? = nil) -> UserDefaults? {
        let groupID = appGroupID ?? currentAppGroupID
        return UserDefaults(suiteName: groupID)
    }

    /// Writes the mirror handoff state to App Group UserDefaults.
    public static func writeHandoff(_ handoff: MirrorHandoff, to defaults: UserDefaults) {
        defaults.set(handoff.quality.rawValue, forKey: keyQuality)

        switch handoff.selection {
        case .device(let device):
            defaults.set("device", forKey: keyTargetType)
            if let data = try? JSONEncoder().encode(device) {
                defaults.set(data, forKey: keyTargetDevice)
            }
        case .noneSelected:
            defaults.set("noneSelected", forKey: keyTargetType)
            defaults.removeObject(forKey: keyTargetDevice)
        }
    }

    /// Reads the mirror handoff state from App Group UserDefaults.
    /// Returns nil if no handoff target or quality has been configured.
    public static func readHandoff(from defaults: UserDefaults) -> MirrorHandoff? {
        guard let targetType = defaults.string(forKey: keyTargetType) ?? (defaults.object(forKey: keyQuality) != nil ? "noneSelected" : nil) else {
            return nil
        }

        let qualityRaw = defaults.string(forKey: keyQuality) ?? "high"
        let quality = MirrorQuality(rawValue: qualityRaw) ?? .high

        let selection: MirrorHandoff.Selection
        if targetType == "device",
           let data = defaults.data(forKey: keyTargetDevice),
           let device = try? JSONDecoder().decode(DiscoveredDevice.self, from: data) {
            selection = .device(device)
        } else {
            selection = .noneSelected
        }

        return MirrorHandoff(selection: selection, quality: quality)
    }

    /// Clears any stored handoff state from App Group UserDefaults.
    public static func clearHandoff(from defaults: UserDefaults) {
        defaults.removeObject(forKey: keyTargetType)
        defaults.removeObject(forKey: keyTargetDevice)
        defaults.removeObject(forKey: keyQuality)
    }
}
