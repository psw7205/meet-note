import NoteCore
import SwiftUI

struct LiveRecordingView: View {
    @Bindable var appState: AppState

    @State private var isSearchVisible = false
    @State private var searchQuery = ""
    @State private var currentMatchIndex = 0

    private var segments: [TranscriptSegment] {
        appState.coordinator.liveSegments
    }

    private var matches: [TranscriptMatch] {
        TranscriptSearchEngine.matches(in: segments, query: searchQuery)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(.red)
                        .frame(width: 9, height: 9)
                    Text("녹음 중 · \(RecordingCoordinator.formatElapsedClock(seconds: appState.coordinator.elapsedSeconds))")
                        .font(.headline.monospacedDigit())
                }

                Text("Hex 연결됨")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.green.opacity(0.14), in: Capsule())
                    .foregroundStyle(.green)

                Spacer()

                Button {
                    isSearchVisible.toggle()
                    if !isSearchVisible {
                        searchQuery = ""
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.bordered)
                .help("이 미팅 내용 검색 (⌘F)")

                Button {
                    Task { await appState.toggleRecording() }
                } label: {
                    Label("녹음 중지", systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }

            if isSearchVisible {
                InlineSearchBar(
                    query: $searchQuery,
                    matchCount: matches.count,
                    currentIndex: clampedMatchIndex,
                    onPrevious: { stepMatch(by: -1) },
                    onNext: { stepMatch(by: 1) },
                    onClose: {
                        isSearchVisible = false
                        searchQuery = ""
                    }
                )
            }

            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    if segments.isEmpty {
                        ContentUnavailableView(
                            "실시간 전사를 기다리는 중...",
                            systemImage: "waveform",
                            description: Text("대화가 시작되면 화자별 전사가 여기에 실시간으로 표시되고 .md 파일에 자동 저장됩니다.")
                        )
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                                    TranscriptSegmentRow(
                                        segment: segment,
                                        highlightQuery: isSearchVisible ? searchQuery : "",
                                        isActiveMatch: activeMatchSegmentIndex == index
                                    )
                                    .id(segment.id)
                                }
                                Color.clear
                                    .frame(height: 1)
                                    .id("live-bottom-anchor")
                            }
                            .padding(16)
                        }
                        .onScrollGeometryChange(for: Bool.self) { geometry in
                            let distanceFromBottom = geometry.contentSize.height
                                - (geometry.contentOffset.y + geometry.containerSize.height)
                            return distanceFromBottom > 60
                        } action: { _, scrolledUp in
                            if scrolledUp {
                                appState.coordinator.pauseAutoScroll()
                            } else if !isSearchVisible {
                                appState.coordinator.resumeAutoScroll()
                            }
                        }
                        .onChange(of: segments.count) { _, _ in
                            if !appState.coordinator.isAutoScrollPaused {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo("live-bottom-anchor", anchor: .bottom)
                                }
                            }
                        }
                        .onChange(of: currentMatchIndex) { _, _ in
                            scrollToCurrentMatch(proxy: proxy)
                        }
                        .onChange(of: searchQuery) { _, _ in
                            currentMatchIndex = 0
                            if !matches.isEmpty {
                                appState.coordinator.pauseAutoScroll()
                                scrollToCurrentMatch(proxy: proxy)
                            }
                        }
                    }

                    if appState.coordinator.isAutoScrollPaused {
                        Button {
                            appState.coordinator.resumeAutoScroll()
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("live-bottom-anchor", anchor: .bottom)
                            }
                        } label: {
                            let badge = appState.coordinator.unreadNewSegmentCount > 0
                                ? " (+\(appState.coordinator.unreadNewSegmentCount))"
                                : ""
                            Label("최신으로\(badge)", systemImage: "arrow.down")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                        }
                        .buttonStyle(.borderedProminent)
                        .clipShape(Capsule())
                        .shadow(radius: 4)
                        .padding(16)
                    }
                }
            }
        }
        .onChange(of: appState.inlineSearchTriggerCount) { _, _ in
            isSearchVisible = true
        }
    }

    private var clampedMatchIndex: Int {
        guard !matches.isEmpty else { return 0 }
        return min(max(0, currentMatchIndex), matches.count - 1)
    }

    private var activeMatchSegmentIndex: Int? {
        guard !matches.isEmpty else { return nil }
        return matches[clampedMatchIndex].segmentIndex
    }

    private func stepMatch(by delta: Int) {
        guard !matches.isEmpty else { return }
        appState.coordinator.pauseAutoScroll()
        currentMatchIndex = (clampedMatchIndex + delta + matches.count) % matches.count
    }

    private func scrollToCurrentMatch(proxy: ScrollViewProxy) {
        guard let segIdx = activeMatchSegmentIndex, segments.indices.contains(segIdx) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            proxy.scrollTo(segments[segIdx].id, anchor: .center)
        }
    }
}

struct TranscriptSegmentRow: View {
    let segment: TranscriptSegment
    let highlightQuery: String
    let isActiveMatch: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(MarkdownCodec.formatTimestamp(offsetMs: segment.offsetMs))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)

            Text(segment.speaker)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(speakerColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(speakerColor)

            Text(highlightedAttributedText)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(isActiveMatch ? Color.yellow.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
    }

    private var speakerColor: Color {
        segment.speaker.lowercased() == "you" ? .blue : .purple
    }

    private var highlightedAttributedText: AttributedString {
        var attributed = AttributedString(segment.text)
        let ranges = TranscriptSearchEngine.matches(in: segment.text, query: highlightQuery)
        for range in ranges {
            if let attrRange = Range(range, in: attributed) {
                attributed[attrRange].backgroundColor = isActiveMatch ? .yellow.opacity(0.6) : .yellow.opacity(0.28)
            }
        }
        return attributed
    }
}
