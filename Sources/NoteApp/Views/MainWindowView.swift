import NoteCore
import SwiftUI

struct MainWindowView: View {
    @Bindable var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            HexStatusBanner(
                availability: appState.hexAvailability,
                onRefresh: { Task { await appState.refreshHexStatus() } },
                onOpenHex: { appState.openHexApp() }
            )

            if let recovered = appState.coordinator.recoverableSession {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.counterclockwise.circle.fill")
                        .foregroundStyle(.blue)
                    Text("이전에 마감되지 않은 녹음 세션이 있습니다\(recovered.note.map { " (\($0.title))" } ?? "").")
                        .font(.subheadline)
                    Spacer()
                    if recovered.hexSessionID != nil {
                        Button("녹음 이어보기") {
                            Task {
                                await appState.coordinator.resumeRecoveredSession(in: appState.settings.notesDirectoryURL)
                                appState.isViewingLiveRecording = true
                                appState.selectedNoteID = appState.coordinator.phase.activeNoteID
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button("종료 및 마감") {
                        Task {
                            await appState.coordinator.finalizeRecoveredSession(
                                in: appState.settings.notesDirectoryURL,
                                settings: appState.settings
                            )
                            appState.reloadNotes()
                        }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.blue.opacity(0.1))
                .overlay(alignment: .bottom) { Divider() }
            }

            if let bannerError = appState.bannerError ?? appState.coordinator.lastError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(bannerError)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer()
                    Button("닫기") {
                        appState.bannerError = nil
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.red.opacity(0.1))
                .overlay(alignment: .bottom) { Divider() }
            }

            NavigationSplitView {
                SidebarView(appState: appState)
                    .navigationSplitViewColumnWidth(min: 240, ideal: 270, max: 340)
            } detail: {
                if appState.isViewingLiveRecording && appState.coordinator.phase.isRecording {
                    LiveRecordingView(appState: appState)
                } else if let note = appState.selectedNote {
                    NoteDetailView(appState: appState, note: note)
                } else {
                    ContentUnavailableView(
                        "미팅을 선택하거나 새 녹음을 시작하세요",
                        systemImage: "waveform.and.magnifyingglass"
                    )
                }
            }
        }
    }
}
