import Foundation
import NoteCore
import Observation

@MainActor
@Observable
final class NoteLibrary {
    private(set) var notes: [MeetingNote] = []
    private(set) var filteredNotes: [MeetingNote] = []
    var selectedNoteID: URL?
    var editingTitleNoteID: URL?
    var query = "" {
        didSet { filter() }
    }
    var errorMessage: String?

    let store: MarkdownNoteStore
    private var directory: URL?
    private var watcher: FolderWatcher?
    private var searchTask: Task<Void, Never>?
    private var reloadID = 0

    init(store: MarkdownNoteStore) {
        self.store = store
    }

    var selectedNote: MeetingNote? {
        notes.first { $0.id == selectedNoteID }
    }

    func open(_ url: URL) async {
        watcher?.stop()
        reloadID += 1
        directory = url
        selectedNoteID = nil
        notes = []
        query = ""
        let watcher = FolderWatcher(directory: url) { [weak self] in
            Task { @MainActor in await self?.reload() }
        }
        self.watcher = watcher
        do {
            try await watcher.start()
        } catch {
            errorMessage = "폴더 변경 감시 실패: \(error.localizedDescription)"
        }
        guard self.watcher === watcher else {
            watcher.stop()
            return
        }
        await reload()
    }

    func reload() async {
        guard let directory else { return }
        reloadID += 1
        let id = reloadID
        do {
            let fresh = try await store.loadAll(in: directory)
            guard id == reloadID else { return }
            notes = MeetingNote.mergeReloadedNotes(fresh, into: notes, preservingTitleOf: editingTitleNoteID)
            if selectedNote == nil { selectedNoteID = notes.first?.id }
            filter()
        } catch is CancellationError {
            return
        } catch {
            if id == reloadID { errorMessage = "회의록을 불러오지 못했습니다: \(error.localizedDescription)" }
        }
    }

    private func filter() {
        searchTask?.cancel()
        guard !query.isEmpty else {
            filteredNotes = notes
            return
        }
        searchTask = Task { [store, notes, query, weak self] in
            let results = await store.search(notes, query: query)
            guard !Task.isCancelled else { return }
            self?.filteredNotes = results
        }
    }

    func finishEditing(_ note: MeetingNote, title: String) {
        guard editingTitleNoteID == note.id else { return }
        editingTitleNoteID = nil
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != note.title, notes.contains(where: { $0.id == note.id }) else { return }
        Task {
            do {
                _ = try await store.updateTitle(of: note, to: trimmed)
            } catch {
                errorMessage = "제목 저장 실패: \(error.localizedDescription)"
            }
            await reload()
        }
    }

    func trash(_ note: MeetingNote) async {
        do {
            try await store.trash(note)
            await reload()
        } catch {
            errorMessage = "파일 삭제 실패: \(error.localizedDescription)"
        }
    }
}
