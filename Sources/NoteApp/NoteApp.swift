import AppKit
import NoteCore
import SwiftUI

final class NoteAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct NoteApp: App {
    @NSApplicationDelegateAdaptor(NoteAppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        Window("회의록", id: "main") {
            MainWindowView(appState: appState)
                .frame(minWidth: 780, minHeight: 520)
                .task {
                    await appState.bootstrap()
                }
        }
        .defaultSize(width: 980, height: 660)
        .commands {
            SidebarCommands()
            FindInMeetingCommands()
            CommandMenu("녹음") {
                RecordingButton(appState: appState)
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }

        MenuBarExtra {
            MenuBarView(appState: appState)
        } label: {
            if appState.coordinator.phase.isRecording {
                HStack(spacing: 4) {
                    Image(systemName: "record.circle.fill")
                        .foregroundStyle(.red)
                    Text(RecordingCoordinator.formatElapsedClock(seconds: appState.coordinator.elapsedSeconds))
                        .monospacedDigit()
                }
            } else {
                Image(systemName: "waveform")
            }
        }

        Settings {
            SettingsView(appState: appState)
                .frame(width: 560, height: 500)
        }
    }
}
