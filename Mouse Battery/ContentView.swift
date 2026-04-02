import SwiftUI
import AppKit

struct ContentView: View {
    @ObservedObject var monitor: MouseBatteryMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(monitor.snapshot?.deviceName ?? "Logitech Mouse")
                .font(.headline)

            if let snapshot = monitor.snapshot {
                Text("\(snapshot.batteryPercent)%")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .monospacedDigit()

                Text("ID: \(snapshot.deviceId)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(snapshot.isCharging ? "Charging" : "Discharging")
                    .font(.subheadline)

                if let mileageHours = snapshot.mileageHours {
                    Text("About \(Int(mileageHours.rounded())) hours left")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("Updated \(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(monitor.statusMessage)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Button("Refresh Now") {
                monitor.refresh()
            }

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
        }
        .padding(14)
        .frame(width: 250)
    }
}

#Preview {
    ContentView(monitor: MouseBatteryMonitor())
}
