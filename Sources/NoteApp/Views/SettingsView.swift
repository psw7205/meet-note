import AppKit
import NoteCore
import SwiftUI

struct SettingsView: View {
    @Bindable var appState: AppState
    @State private var draft: AppSettings = .default
    @State private var notesDirectoryInput: String = ""
    @State private var hexBinaryPathInput: String = ""
    @State private var newPromptName: String = ""

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("일반", systemImage: "gearshape") }

            summarizerTab
                .tabItem { Label("AI 요약", systemImage: "sparkles") }

            promptsTab
                .tabItem { Label("프롬프트", systemImage: "text.quote") }
        }
        .padding(16)
        .onAppear {
            draft = appState.settings
            notesDirectoryInput = appState.settings.notesDirectoryPath
            hexBinaryPathInput = appState.settings.hexBinaryPathOverride ?? ""
        }
        .onChange(of: draft) { _, updated in
            appState.saveSettings(updated)
        }
    }

    private var generalTab: some View {
        Form {
            Section("미팅 노트 저장 폴더 (최상위 .md 플랫 탐색)") {
                HStack {
                    TextField("폴더 경로", text: $notesDirectoryInput)
                        .onSubmit {
                            applyNotesDirectoryInput()
                        }
                    Button("적용") {
                        applyNotesDirectoryInput()
                    }
                    .disabled(notesDirectoryInput.trimmingCharacters(in: .whitespacesAndNewlines) == draft.notesDirectoryPath)
                    Button("폴더 선택...") {
                        pickNotesDirectory()
                    }
                }
                Text("Obsidian vault 사용 시 루트가 아니라 전용 하위 폴더(예: Vault/Meetings)를 지정하세요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Hex 녹음·전사 코어") {
                HStack {
                    Text("상태")
                    Spacer()
                    Text(hexStatusText)
                        .foregroundStyle(appState.hexAvailability == .ready ? .green : .orange)
                }
                HStack {
                    TextField("hex 바이너리 경로 (비워두면 PATH 자동 탐색)", text: $hexBinaryPathInput)
                        .onSubmit {
                            applyHexBinaryPathInput()
                        }
                    Button("적용") {
                        applyHexBinaryPathInput()
                    }
                    .disabled(normalizedHexOverride == draft.hexBinaryPathOverride)
                }
                HStack {
                    Button("Hex 앱 / 설정 열기") {
                        appState.openHexApp()
                    }
                    Button("상태 새로고침") {
                        Task { await appState.refreshHexStatus() }
                    }
                }
                Text("마이크·시스템 오디오 소스 및 STT 모델·언어 설정은 Hex 앱 설정을 따릅니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var summarizerTab: some View {
        Form {
            Section("개인 구독 CLI 요약기") {
                Picker("기본 요약기", selection: $draft.selectedPreset) {
                    ForEach(SummarizerPresetID.allCases) { preset in
                        let status = appState.isSummarizerAvailable(preset) ? "사용 가능" : "미설치"
                        Text("\(preset.displayName) (\(status))").tag(preset)
                    }
                }

                Toggle("녹음 종료 후 자동으로 요약 실행", isOn: $draft.autoSummarizeAfterRecording)

                Stepper(
                    "타임아웃: \(draft.summaryTimeoutSeconds)초",
                    value: $draft.summaryTimeoutSeconds,
                    in: 30...900,
                    step: 30
                )
            }

            Section("Custom CLI 템플릿") {
                TextField("명령 템플릿", text: $draft.customCommandTemplate)
                    .font(.system(.body, design: .monospaced))
                Text("치환 변수: {prompt}, {transcript_file} (전사 원문은 stdin으로도 전달됩니다)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var promptsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("기본 프롬프트", selection: $draft.activePromptPresetID) {
                    ForEach(draft.promptPresets) { preset in
                        Text(preset.name).tag(preset.id)
                    }
                }

                Button("삭제", role: .destructive) {
                    deleteActivePromptPreset()
                }
                .disabled(draft.promptPresets.count <= 1)
            }

            if let idx = draft.promptPresets.firstIndex(where: { $0.id == draft.activePromptPresetID }) {
                TextEditor(text: $draft.promptPresets[idx].body)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 150)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            }

            Divider()

            HStack {
                TextField("새 프리셋 이름", text: $newPromptName)
                Button("프리셋 추가") {
                    let name = newPromptName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    let created = PromptPreset(name: name, body: AppSettings.defaultPromptPreset.body)
                    draft.promptPresets.append(created)
                    draft.activePromptPresetID = created.id
                    newPromptName = ""
                }
                .disabled(newPromptName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var normalizedHexOverride: String? {
        let trimmed = hexBinaryPathInput.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var hexStatusText: String {
        switch appState.hexAvailability {
        case .checking: return "확인 중..."
        case .ready: return "연결됨"
        case .daemonStopped: return "Hex 미실행"
        case .notInstalled: return "미설치"
        }
    }

    private func applyNotesDirectoryInput() {
        let trimmed = notesDirectoryInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        draft.notesDirectoryPath = trimmed
    }

    private func applyHexBinaryPathInput() {
        draft.hexBinaryPathOverride = normalizedHexOverride
    }

    private func deleteActivePromptPreset() {
        guard draft.promptPresets.count > 1 else { return }
        draft.promptPresets.removeAll(where: { $0.id == draft.activePromptPresetID })
        if let first = draft.promptPresets.first {
            draft.activePromptPresetID = first.id
        }
    }

    private func pickNotesDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            notesDirectoryInput = url.path
            draft.notesDirectoryPath = url.path
        }
    }
}
