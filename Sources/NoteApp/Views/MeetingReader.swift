import NoteCore
import SwiftUI

struct MeetingReader: View {
    let content: ReadingContent
    var live: RecordingCoordinator?
    @State private var focusRequest = 0
    @State private var query = ""
    @State private var matchIndex = 0
    @State private var matches: [TranscriptMatch] = []
    @State private var searched: ReaderSearch?

    var body: some View {
        let search = ReaderSearch(content: content, query: query)
        let matches = searched == search ? self.matches : []
        let index = min(matchIndex, max(0, matches.count - 1))
        let current = matches.isEmpty ? nil : matches[index]
        let byRow = Dictionary(grouping: matches, by: \.segmentIndex)

        VStack(spacing: 0) {
            if focusRequest > 0 {
                InlineSearchBar(
                    query: Binding(get: { query }, set: { value in
                        matchIndex = 0
                        query = value
                    }),
                    matchCount: matches.count, currentIndex: index,
                    focusRequest: focusRequest,
                    onStep: { delta in
                        guard !matches.isEmpty else { return }
                        matchIndex = (index + delta + matches.count) % matches.count
                    },
                    onClose: {
                        query = ""
                        focusRequest = 0
                    }
                )
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        switch content {
                        case .transcript(let segments):
                            ForEach(segments.indices, id: \.self) { row in
                                let segment = segments[row]
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(MarkdownCodec.formatTimestamp(offsetMs: segment.offsetMs))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 68, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(segment.speaker)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                        Text(highlight(AttributedString(segment.text), matches: byRow[row], current: current))
                                            .lineSpacing(4)
                                    }
                                }
                                .id(row)
                            }
                        case .markdown(let paragraphs), .plainText(let paragraphs):
                            ForEach(paragraphs.indices, id: \.self) { row in
                                let paragraph = paragraphs[row]
                                Text(highlight(paragraph.text, matches: byRow[row], current: current))
                                    .font(paragraph.isHeading ? .title3.weight(.semibold) : .body)
                                    .lineSpacing(4)
                                    .padding(.top, paragraph.isHeading && row != 0 ? 10 : 0)
                                    .id(row)
                            }
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .textSelection(.enabled)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .overlay {
                    if case .transcript(let segments) = content, segments.isEmpty {
                        ContentUnavailableView("대화를 기다리는 중", systemImage: "waveform")
                    } else if case .plainText(let rows) = content, rows.isEmpty {
                        ContentUnavailableView("전사 원문이 없습니다", systemImage: "text.alignleft")
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let live, live.isAutoScrollPaused {
                        let count = live.unreadNewSegmentCount
                        Button(count > 0 ? "최신으로 (+\(count))" : "최신으로", systemImage: "arrow.down") {
                            live.resumeAutoScroll()
                            proxy.scrollTo("end", anchor: .bottom)
                        }
                        .buttonStyle(.borderedProminent)
                        .padding()
                    }
                }
                .defaultScrollAnchor(live == nil ? nil : .bottom, for: .initialOffset)
                .defaultScrollAnchor(live?.isAutoScrollPaused == false ? .bottom : nil, for: .sizeChanges)
                .onScrollPhaseChange { previous, phase, context in
                    guard let live else { return }
                    if phase == .interacting {
                        live.pauseAutoScroll()
                    } else if phase == .idle && (previous == .decelerating || previous == .interacting) {
                        let geometry = context.geometry
                        if geometry.contentSize.height - geometry.visibleRect.maxY <= 60 {
                            live.resumeAutoScroll()
                        }
                    }
                }
                .onChange(of: current, initial: true) { _, _ in
                    if let current {
                        live?.pauseAutoScroll()
                        proxy.scrollTo(current.segmentIndex, anchor: .center)
                    }
                }
                .id(content.isTranscript)
            }
        }
        .task(id: search) {
            let results = await content.matches(query: query)
            guard !Task.isCancelled else { return }
            self.matches = results
            searched = search
        }
        .focusedSceneValue(\.findInMeeting, $focusRequest)
        .toolbar {
            ToolbarItem {
                Button("본문에서 찾기", systemImage: "magnifyingglass") { focusRequest += 1 }
                    .help("본문에서 찾기 (⌘F)")
            }
        }
        .onChange(of: content.isTranscript) { _, _ in matchIndex = 0 }
    }

    private func highlight(_ source: AttributedString, matches: [TranscriptMatch]?, current: TranscriptMatch?) -> AttributedString {
        guard let matches else { return source }
        var text = source
        for match in matches {
            if let range = Range(match.range, in: text) {
                text[range].backgroundColor = Color.yellow.opacity(match.id == current?.id ? 0.75 : 0.25)
                if match.id == current?.id {
                    text[range].foregroundColor = .black
                }
            }
        }
        return text
    }
}
