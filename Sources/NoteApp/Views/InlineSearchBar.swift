import SwiftUI

extension FocusedValues {
    @Entry var findInMeeting: Binding<Int>?
}

struct FindInMeetingCommands: Commands {
    @FocusedValue(\.findInMeeting) private var find

    var body: some Commands {
        CommandGroup(before: .textEditing) {
            Button("본문에서 찾기") { find?.wrappedValue += 1 }
                .keyboardShortcut("f")
                .disabled(find == nil)
        }
    }
}

struct InlineSearchBar: View {
    @Binding var query: String
    let matchCount: Int
    let currentIndex: Int
    let focusRequest: Int
    let onStep: (Int) -> Void
    let onClose: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            TextField("본문에서 찾기", text: $query)
                .accessibilityIdentifier("meeting.find")
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { onStep(1) }
                .onExitCommand(perform: onClose)
                .task(id: focusRequest) {
                    await Task.yield()
                    focused = true
                }

            if !query.isEmpty {
                Text(matchCount == 0 ? "결과 없음" : "\(currentIndex + 1)/\(matchCount)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ControlGroup {
                Button("이전 결과", systemImage: "chevron.up") { onStep(-1) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("다음 결과", systemImage: "chevron.down") { onStep(1) }
                    .keyboardShortcut("g")
            }
            .labelStyle(.iconOnly)
            .disabled(matchCount == 0)
            Button("완료", action: onClose)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}
