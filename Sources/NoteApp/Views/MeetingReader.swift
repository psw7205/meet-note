import NoteCore
import SwiftUI

struct MeetingReader: View {
    let content: ReadingContent?
    var live: RecordingCoordinator?
    @State private var focusRequest = 0
    @State private var query = ""
    @State private var matchIndex = 0
    @State private var jumpRequest = 0
    @State private var results: SearchResults?

    var body: some View {
        let search = query.isEmpty ? nil : content.map { ReaderSearch(content: $0, query: query) }
        let active = results?.search == search ? results : nil
        let matches = active?.matches ?? []
        let index = min(matchIndex, max(0, matches.count - 1))
        let current = matches.isEmpty ? nil : matches[index]

        VStack(spacing: 0) {
            if focusRequest > 0 {
                InlineSearchBar(
                    query: $query,
                    matchCount: matches.count, currentIndex: index,
                    focusRequest: focusRequest,
                    onStep: { delta in
                        guard !matches.isEmpty else { return }
                        jump(to: (index + delta + matches.count) % matches.count)
                    },
                    onClose: {
                        query = ""
                        focusRequest = 0
                    }
                )
            }
            if let content {
                SelectableMeetingText(
                    content: content, results: active, current: current,
                    jumpRequest: jumpRequest, live: live, followsEnd: live?.isAutoScrollPaused == false
                )
                .id(content.isTranscript)
                .overlay {
                    if case .transcript(let segments) = content, segments.isEmpty {
                        ContentUnavailableView("대화를 기다리는 중", systemImage: "waveform")
                    } else if case .plainText(let rows) = content, rows.isEmpty {
                        ContentUnavailableView("전사 원문이 없습니다", systemImage: "text.alignleft")
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let live { ResumeAutoScrollButton(live: live) }
                }
            } else {
                ProgressView("회의록을 불러오는 중…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: search) {
            guard let search else {
                if results != nil { results = nil }
                return
            }
            let found = await SearchResults.find(search)
            guard !Task.isCancelled else { return }
            // A new transcript snapshot refreshes highlights without moving the reader.
            let refreshing = live != nil && results?.search.query == search.query && results?.matches.isEmpty == false
            if !refreshing && !found.matches.isEmpty {
                jump(to: 0)
            }
            results = found
        }
        .focusedSceneValue(\.findInMeeting, $focusRequest)
        .toolbar {
            ToolbarItem {
                Button("본문에서 찾기", systemImage: "magnifyingglass") { focusRequest += 1 }
                    .help("본문에서 찾기 (⌘F)")
            }
        }
    }

    private func jump(to index: Int) {
        matchIndex = index
        jumpRequest += 1
        live?.pauseAutoScroll()
    }
}

private struct ResumeAutoScrollButton: View {
    let live: RecordingCoordinator

    var body: some View {
        if live.isAutoScrollPaused {
            let count = live.unreadNewSegmentCount
            Button(count > 0 ? "최신으로 (+\(count))" : "최신으로", systemImage: "arrow.down") {
                live.resumeAutoScroll()
            }
            .buttonStyle(.borderedProminent)
            .padding()
        }
    }
}
