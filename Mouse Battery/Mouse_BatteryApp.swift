import SwiftUI
import AppKit
import ServiceManagement

enum LaunchAtLoginManager {
    static func enable() {
        do {
            try SMAppService.mainApp.register()
        } catch {
            NSLog("Failed to register Mouse Battery as a login item: \(error.localizedDescription)")
        }
    }
}

enum MouseMenuBarImage {
    static let template = NSImage(
        systemSymbolName: "computermouse.fill",
        accessibilityDescription: "Mouse Battery"
    ) ?? NSImage()
}

struct MouseMenuBarIcon: View {
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Image(nsImage: MouseMenuBarImage.template)
                .renderingMode(.template)

            Text(text)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
    }
}

@main
struct Mouse_BatteryApp: App {
    @StateObject private var monitor = MouseBatteryMonitor()

    init() {
        LaunchAtLoginManager.enable()
    }

    var body: some Scene {
        MenuBarExtra {
            ContentView(monitor: monitor)
        } label: {
            MouseMenuBarIcon(text: menuBarText)
        }
    }

    private var menuBarText: String {
        if let snapshot = monitor.snapshot {
            return "\(snapshot.batteryPercent)%"
        }

        return "--"
    }
}
