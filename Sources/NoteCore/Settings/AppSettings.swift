import Foundation

public enum SummarizerPresetID: String, Codable, CaseIterable, Identifiable, Sendable {
    case agy
    case claude
    case codex
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .agy: return "agy"
        case .claude: return "claude"
        case .codex: return "codex"
        case .custom: return "Custom CLI"
        }
    }
}

public struct PromptPreset: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var body: String

    public init(id: String = UUID().uuidString, name: String, body: String) {
        self.id = id
        self.name = name
        self.body = body
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var notesDirectoryPath: String
    public var selectedPreset: SummarizerPresetID
    public var customCommandTemplate: String
    public var promptPresets: [PromptPreset]
    public var activePromptPresetID: String
    public var autoSummarizeAfterRecording: Bool
    public var hexBinaryPathOverride: String?
    public var summaryTimeoutSeconds: Int

    public init(
        notesDirectoryPath: String,
        selectedPreset: SummarizerPresetID,
        customCommandTemplate: String,
        promptPresets: [PromptPreset],
        activePromptPresetID: String,
        autoSummarizeAfterRecording: Bool,
        hexBinaryPathOverride: String?,
        summaryTimeoutSeconds: Int
    ) {
        self.notesDirectoryPath = notesDirectoryPath
        self.selectedPreset = selectedPreset
        self.customCommandTemplate = customCommandTemplate
        self.promptPresets = promptPresets
        self.activePromptPresetID = activePromptPresetID
        self.autoSummarizeAfterRecording = autoSummarizeAfterRecording
        self.hexBinaryPathOverride = hexBinaryPathOverride
        self.summaryTimeoutSeconds = summaryTimeoutSeconds
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.default
        notesDirectoryPath = try values.decodeIfPresent(String.self, forKey: .notesDirectoryPath) ?? defaults.notesDirectoryPath
        let preset = try values.decodeIfPresent(SummarizerPresetID.self, forKey: .selectedPreset)
        selectedPreset = preset ?? defaults.selectedPreset
        let auto = try values.decodeIfPresent(Bool.self, forKey: .autoSummarizeAfterRecording)
        autoSummarizeAfterRecording = preset != nil && auto == true
        let template = try values.decodeIfPresent(String.self, forKey: .customCommandTemplate) ?? ""
        customCommandTemplate = template == #"agy -p --disable-slash-commands "{prompt}""#
            ? defaults.customCommandTemplate : template
        promptPresets = try values.decodeIfPresent([PromptPreset].self, forKey: .promptPresets) ?? []
        if promptPresets.isEmpty { promptPresets = defaults.promptPresets }
        let active = try values.decodeIfPresent(String.self, forKey: .activePromptPresetID)
        activePromptPresetID = promptPresets.first { $0.id == active }?.id ?? promptPresets[0].id
        hexBinaryPathOverride = try values.decodeIfPresent(String.self, forKey: .hexBinaryPathOverride)
        summaryTimeoutSeconds = try values.decodeIfPresent(Int.self, forKey: .summaryTimeoutSeconds)
            ?? defaults.summaryTimeoutSeconds
    }

    public var notesDirectoryURL: URL {
        let expanded = (notesDirectoryPath as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    public var activePromptPreset: PromptPreset {
        promptPresets.first(where: { $0.id == activePromptPresetID })
            ?? promptPresets.first
            ?? Self.defaultPromptPreset
    }

    public static let defaultPromptPreset = PromptPreset(
        id: "default-meeting",
        name: "기본 미팅 요약",
        body: """
        아래 미팅 전사 원문을 읽고 한국어로 간결하게 요약해 주세요(원문에 영어 용어가 있으면 자연스럽게 유지).
        불필요한 인사말이나 서론 없이 아래 마크다운 섹션만 출력하세요:

        ### 핵심 요약
        - 주요 논의 내용을 핵심 불릿으로 정리

        ### 결정 사항
        - 확정된 의사결정 (없으면 "- 없음")

        ### 액션 아이템
        - [ ] 담당자(알 수 있으면)와 할 일 (없으면 "- 없음")
        """
    )

    public static var `default`: AppSettings {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return AppSettings(
            notesDirectoryPath: "\(home)/Documents/MeetingNotes",
            selectedPreset: .agy,
            customCommandTemplate: #"{ printf '%s\n\n' "{prompt}"; cat; } | agy --disable-slash-commands"#,
            promptPresets: [defaultPromptPreset],
            activePromptPresetID: defaultPromptPreset.id,
            autoSummarizeAfterRecording: true,
            hexBinaryPathOverride: nil,
            summaryTimeoutSeconds: 300
        )
    }
}

public actor SettingsStore {
    public let configURL: URL

    public init(configURL: URL = SettingsStore.defaultConfigURL) {
        self.configURL = configURL
    }

    public static var defaultConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/note/config.json")
    }

    public func load() throws -> AppSettings {
        do {
            let data = try Data(contentsOf: configURL)
            return try JSONDecoder().decode(AppSettings.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return .default
        }
    }

    public func save(_ settings: AppSettings) throws {
        let dir = configURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        try data.write(to: configURL, options: [.atomic])
    }
}
