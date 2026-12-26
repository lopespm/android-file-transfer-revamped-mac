import AndroidFileTransferRevampedCore
import Foundation
import Observation

@MainActor
@Observable
final class DeviceListViewModel {
    var devices: [Device] = []
    var selectedDevice: Device? {
        didSet {
            if let selectedDevice {
                UserDefaults.standard.set(selectedDevice.id, forKey: "lastDeviceID")
                UserDefaults.standard.set(selectedDevice.displayName, forKey: "lastDeviceName")
            }
        }
    }
    var diagnostic: Diagnostic?
    var isLoading = false

    private let transport: any DeviceTransport
    private let defaults = UserDefaults.standard

    init(transport: any DeviceTransport) {
        self.transport = transport
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let enumerated = try await transport.enumerateDevices()
            if devices != enumerated {
                devices = enumerated
            }
            if enumerated.isEmpty {
                selectedDevice = nil
                diagnostic = .noDevice()
            } else {
                diagnostic = nil
                let lastID = defaults.string(forKey: "lastDeviceID")
                let lastName = defaults.string(forKey: "lastDeviceName")
                if let current = selectedDevice, devices.contains(current) {
                    // Keep the exact selected device while refreshing the list.
                    if let exact = devices.first(where: { $0 == current }) {
                        selectedDevice = exact
                    }
                } else if let current = selectedDevice,
                          let stableMatch = Self.matchStableIdentity(current, in: devices) {
                    // Bus/devnum values can change when a device reconnects.
                    selectedDevice = stableMatch
                } else if let lastID, let match = devices.first(where: { $0.id == lastID }) {
                    selectedDevice = match
                } else if let lastName, let match = devices.first(where: { $0.displayName == lastName }) {
                    selectedDevice = match
                } else if devices.count == 1 {
                    selectedDevice = devices.first
                } else {
                    selectedDevice = nil
                }
            }
        } catch let error as TransportError {
            devices = []
            selectedDevice = nil
            diagnostic = error.diagnostic
        } catch {
            diagnostic = .generic()
        }
    }

    func select(_ device: Device) {
        selectedDevice = device
        diagnostic = nil
    }

    static func matchStableIdentity(_ device: Device, in devices: [Device]) -> Device? {
        let matches = devices.filter { candidate in
            candidate.vendor == device.vendor && candidate.product == device.product
        }
        return matches.count == 1 ? matches.first : nil
    }
}
