import Foundation
import ExternalAccessory
import UIKit
import PillionCore

/// Observes `EAAccessoryManager` in real time so the Home screen shows whether the Yamaha
/// NaviLite iAP2 accessory is already connected before starting the broadcast.
final class BikeAccessoryMonitor {
    private let onChange: (BikeAccessoryState) -> Void
    private var observers: [NSObjectProtocol] = []
    private var lastState: BikeAccessoryState?

    init(onChange: @escaping (BikeAccessoryState) -> Void) {
        self.onChange = onChange
        let mgr = EAAccessoryManager.shared()
        mgr.registerForLocalNotifications()

        let nc = NotificationCenter.default
        let names: [NSNotification.Name] = [
            .EAAccessoryDidConnect,
            .EAAccessoryDidDisconnect,
            UIApplication.didBecomeActiveNotification,
        ]
        for name in names {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            }
            observers.append(obs)
        }
        refresh()
    }

    deinit {
        let nc = NotificationCenter.default
        for obs in observers {
            nc.removeObserver(obs)
        }
        EAAccessoryManager.shared().unregisterForLocalNotifications()
    }

    func refresh() {
        let descriptors = EAAccessoryManager.shared().connectedAccessories.map {
            BikeAccessoryDescriptor(
                name: $0.name,
                protocolStrings: $0.protocolStrings,
                connectionID: $0.connectionID
            )
        }
        let state = BikeAccessoryMatcher.evaluate(accessories: descriptors)
        if state != lastState {
            lastState = state
            onChange(state)
        }
    }
}
