import SwiftUI

struct InlineSearchBar: View {
    @Binding var query: String
    let matchCount: Int
    let currentIndex: Int
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onClose: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)

            TextField("이 미팅 내용 검색...", text: $query)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit {
                    onNext()
                }
                .onExitCommand {
                    onClose()
                }

            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(matchCount == 0 ? "0/0" : "\(currentIndex + 1)/\(matchCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Button(action: onPrevious) {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(matchCount == 0)

            Button(action: onNext) {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .disabled(matchCount == 0)

            Button(action: onClose) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider()
        }
        .onAppear {
            isFocused = true
        }
    }
}
