import AndroidFileTransferRevampedCore
import SwiftUI

@main
struct AndroidFileTransferRevampedApp: App {
    @State private var deviceList: DeviceListViewModel
    @State private var browser: FileBrowserViewModel
    @State private var transfers: TransferViewModel

    /// Demo mode is opt-in only: it swaps in an in-memory `FakeTransport`
    /// with a simulated Pixel 4a, so it must never be on by accident.
    /// Enable it with the `ANDROID_FILE_TRANSFER_REVAMPED_DEMO=1` environment variable (e.g. in the
    /// Xcode scheme's Run arguments) or the `--demo` launch flag.
    static var isDemo: Bool {
        let environment = ProcessInfo.processInfo.environment
        let demoSetting = environment["ANDROID_FILE_TRANSFER_REVAMPED_DEMO"] ?? environment["AFT_DEMO"]
        return demoSetting == "1"
            || CommandLine.arguments.contains("--demo")
    }

    init() {
        let transport: any DeviceTransport = Self.isDemo ? FakeTransport() : MTPTransport()
        _deviceList = State(initialValue: DeviceListViewModel(transport: transport))
        _browser = State(initialValue: FileBrowserViewModel(transport: transport))
        _transfers = State(initialValue: TransferViewModel(transport: transport))
    }

    var body: some Scene {
        WindowGroup {
            MainWindowView(deviceList: deviceList, browser: browser, transfers: transfers,
                           isDemo: Self.isDemo)
                .frame(minWidth: 900, minHeight: 560)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appSettings) {}
        }
    }
}
