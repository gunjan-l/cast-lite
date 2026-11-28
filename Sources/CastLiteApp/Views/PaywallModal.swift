#if canImport(SwiftUI)
import SwiftUI
import CastCore

/* StoreKit 2 PaywallModal commented out per single-goal requirement (Chromecast screen mirroring only)
public struct PaywallModal: View {
    @Binding public var isPresented: Bool
    public var onEntitlementUnlocked: () -> Void

    public init(
        isPresented: Binding<Bool>,
        onEntitlementUnlocked: @escaping () -> Void = {}
    ) {
        self._isPresented = isPresented
        self.onEntitlementUnlocked = onEntitlementUnlocked
    }

    public var body: some View {
        EmptyView()
    }
}
*/
#endif
