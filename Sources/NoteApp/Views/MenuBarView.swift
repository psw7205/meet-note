import AppKit
import NoteCore
import SwiftUI

struct MenuBarView: View {
    let appState: AppState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if appState.coordinator.phase.isRecording {
                Label(
                    "녹음 중 · \(RecordingCoordinator.formatElapsedClock(seconds: appState.coordinator.elapsedSeconds))",
                    systemImage: "record.circle.fill"
                )
                .foregroundStyle(.red)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            RecordingButton(appState: appState, beforeStart: openMainWindow)

            Divider()

            Button("창 열기") {
                openMainWindow()
            }

            Button("설정...") {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }

            Divider()

            Button("Note 종료") {
                NSApp.terminate(nil)
            }
        }
    }

    private func openMainWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
