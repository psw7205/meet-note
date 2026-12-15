import AppKit
import NoteCore
import SwiftUI

struct SelectableMeetingText: NSViewRepresentable {
    let content: ReadingContent
    let results: SearchResults?
    let current: SearchResults.Match?
    let jumpRequest: Int
    let live: RecordingCoordinator?
    let followsEnd: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = Self.makeScrollView(isTranscript: content.isTranscript)
        let text = scroll.documentView as! NSTextView
        if live != nil {
            text.delegate = context.coordinator
            NotificationCenter.default.addObserver(
                context.coordinator, selector: #selector(Coordinator.scrollStarted),
                name: NSScrollView.willStartLiveScrollNotification, object: scroll
            )
            NotificationCenter.default.addObserver(
                context.coordinator, selector: #selector(Coordinator.scrollEnded),
                name: NSScrollView.didEndLiveScrollNotification, object: scroll
            )
        }
        return scroll
    }

    static func makeScrollView(isTranscript: Bool) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let text = scroll.documentView as! NSTextView
        scroll.drawsBackground = false
        text.drawsBackground = false
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = true
        text.usesInspectorBar = false
        text.usesRuler = false
        text.usesFontPanel = false
        text.usesFindBar = false
        text.usesFindPanel = false
        text.textContainerInset = NSSize(width: 24, height: 12)
        text.textContainer?.lineFragmentPadding = 0
        text.setAccessibilityIdentifier("meeting.body")
        text.setAccessibilityLabel(isTranscript ? "전사 원문" : "회의록 본문")
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.live = live
        coordinator.update(
            scroll.documentView as! NSTextView, content: content, results: results,
            current: current, jumpRequest: jumpRequest, followsEnd: followsEnd
        )
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        weak var live: RecordingCoordinator?
        private let document = MeetingTextDocument()
        private var search: ReaderSearch?
        private var highlighted: NSRange?
        private var lastJumpRequest = 0
        private var ranges: [NSRange] = []
        private var following = false

        func update(
            _ view: NSTextView, content: ReadingContent, results: SearchResults?,
            current: SearchResults.Match?, jumpRequest: Int, followsEnd: Bool
        ) {
            guard let storage = view.textStorage else { return }
            let searchChanged = search != results?.search
            let changed = document.update(storage, with: content)
            let target = current.map { document.range(for: $0) }
            let shouldJump = target != nil && jumpRequest != lastJumpRequest
            if searchChanged || highlighted != target || shouldJump {
                if searchChanged {
                    search = results?.search
                    ranges = results?.matches.map { document.range(for: $0) } ?? []
                }
                highlighted = target
                if let layout = view.textLayoutManager {
                    layout.renderingAttributesValidator = { [weak self] manager, fragment in
                        self?.highlight(manager, in: fragment.rangeInElement)
                    }
                    layout.invalidateRenderingAttributes(for: layout.documentRange)
                    if shouldJump, let target {
                        lastJumpRequest = jumpRequest
                        view.scrollRangeToVisible(target)
                        // A jump may reuse cached fragments without calling the validator.
                        let viewport = layout.textViewportLayoutController
                        viewport.layoutViewport()
                        if let visible = viewport.viewportRange { highlight(layout, in: visible) }
                    }
                    view.needsDisplay = true
                }
            }
            if followsEnd && (!following || changed) {
                view.scrollToEndOfDocument(nil)
            }
            following = followsEnd
        }

        // TextKit asks only for fragments it lays out. Search colors stay out of copied rich text.
        private func highlight(_ layout: NSTextLayoutManager, in range: NSTextRange) {
            guard !ranges.isEmpty, let manager = layout.textContentManager else { return }
            let origin = manager.documentRange.location
            let start = manager.offset(from: origin, to: range.location)
            let end = manager.offset(from: origin, to: range.endLocation)
            var lower = 0
            var upper = ranges.count
            while lower < upper {
                let mid = lower + (upper - lower) / 2
                if ranges[mid].upperBound <= start { lower = mid + 1 } else { upper = mid }
            }
            for match in ranges[lower...] {
                if match.location >= end { break }
                guard let from = manager.location(origin, offsetBy: max(start, match.location)),
                      let to = manager.location(origin, offsetBy: min(end, match.upperBound)),
                      let range = NSTextRange(location: from, end: to) else { continue }
                let attributes: [NSAttributedString.Key: Any] = match == highlighted
                    ? [.foregroundColor: NSColor.black, .backgroundColor: NSColor.systemYellow]
                    : [.backgroundColor: NSColor.systemYellow.withAlphaComponent(0.25)]
                layout.setRenderingAttributes(attributes, for: range)
            }
        }

        @objc func scrollStarted() {
            live?.pauseAutoScroll()
        }

        @objc func scrollEnded(_ notification: Notification) {
            guard let scroll = notification.object as? NSScrollView, let text = scroll.documentView as? NSTextView,
                  text.selectedRange().length == 0, text.bounds.height - text.visibleRect.maxY <= 60 else { return }
            live?.resumeAutoScroll()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            if let text = notification.object as? NSTextView, text.selectedRange().length > 0 {
                live?.pauseAutoScroll()
            }
        }
    }
}
