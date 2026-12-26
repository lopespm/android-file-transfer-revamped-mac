import AndroidFileTransferRevampedCore
import SwiftUI

struct DevicePickerBar: View {
    @Bindable var deviceList: DeviceListViewModel
    @Bindable var browser: FileBrowserViewModel
    var isDemo = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Circle()
                    .fill(deviceList.selectedDevice == nil ? Color.gray : Color.green)
                    .frame(width: 9, height: 9)
                Picker("", selection: Binding(
                    get: { deviceList.selectedDevice },
                    set: { newValue in
                        guard let newValue else { return }
                        deviceList.select(newValue)
                    }
                )) {
                    if deviceList.devices.isEmpty {
                        Text("No device connected").tag(nil as Device?)
                    }
                    ForEach(deviceList.devices) { device in
                        Text(device.displayName).tag(device as Device?)
                    }
                }
                .labelsHidden()
                .accessibilityLabel("Select device")

                if isDemo {
                    Text("Demo")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.2))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                        .help("Demo mode: showing a simulated device, not a real connection")
                }

                Spacer()

                TextField("Search", text: $browser.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .accessibilityLabel("Search files")

                Button {
                    Task { await browser.reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh (⌘R)")
                .accessibilityLabel("Refresh")
            }
            if let storage = browser.currentStorage {
                Text("\(storage.label) · \(Formatting.size(storage.freeBytes)) free of \(Formatting.size(storage.totalBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }
}
