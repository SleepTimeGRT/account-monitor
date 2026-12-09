import AppKit
import SwiftUI

@main
struct AccountMonitorApp: App {
    @StateObject private var model = MonitorModel(readClaudeUsage: ClaudeUsageAccount.read)
    @NSApplicationDelegateAdaptor(MonitorAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("account-monitor", id: "dashboard") {
            TimelineView(.periodic(from: .now, by: 30)) { clock in
                DashboardView(model: model, referenceDate: clock.date)
            }
            .task { appDelegate.model = model; model.start() }
        }
        .defaultSize(width: 960, height: 760)
        .windowResizability(.contentMinSize)
        .commands { CommandGroup(replacing: .newItem) {} }

        MenuBarExtra {
            TimelineView(.periodic(from: .now, by: 30)) { clock in
                MenuSummaryView(model: model, referenceDate: clock.date)
            }
            .task { appDelegate.model = model; model.start() }
        } label: {
            if let image = StatusBarIcon.image {
                Image(nsImage: image)
                    .accessibilityLabel("account-monitor")
            } else {
                Label("account-monitor", systemImage: "gauge.with.dots.needle.33percent")
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(model: model)
                .task { appDelegate.model = model; model.start() }
        }
    }
}

private enum StatusBarIcon {
    static let image: NSImage? = {
        guard
            let regularURL = Bundle.main.url(forResource: "StatusBarIcon", withExtension: "png"),
            let regularData = try? Data(contentsOf: regularURL),
            let regular = NSBitmapImageRep(data: regularData)
        else { return nil }

        let size = NSSize(width: 18, height: 18)
        regular.size = size
        let image = NSImage(size: size)
        image.addRepresentation(regular)

        if let retinaURL = Bundle.main.url(forResource: "StatusBarIcon@2x", withExtension: "png"),
           let retinaData = try? Data(contentsOf: retinaURL),
           let retina = NSBitmapImageRep(data: retinaData) {
            retina.size = size
            image.addRepresentation(retina)
        }

        image.isTemplate = true
        return image
    }()
}

@MainActor
final class MonitorAppDelegate: NSObject, NSApplicationDelegate {
    var model: MonitorModel?

    func applicationWillTerminate(_ notification: Notification) {
        model?.shutdown()
    }
}
