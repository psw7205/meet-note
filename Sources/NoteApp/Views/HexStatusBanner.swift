import AppKit
import NoteCore
import SwiftUI

struct HexStatusBanner: View {
    let availability: HexAvailability
    let onRefresh: () -> Void
    let onOpenHex: () -> Void

    var body: some View {
        switch availability {
        case .checking, .ready:
            EmptyView()
        case .notInstalled:
            bannerContainer(color: .orange) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hex가 설치되어 있지 않습니다")
                        .font(.subheadline.weight(.semibold))
                    Text("녹음·전사 코어로 anomalyco/hex가 필요합니다: brew install --cask anomalyco/tap/hex")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("설치 명령 복사") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("brew install --cask anomalyco/tap/hex", forType: .string)
                }
                .buttonStyle(.bordered)
                Button("다시 확인", action: onRefresh)
                    .buttonStyle(.bordered)
            }
        case .daemonStopped:
            bannerContainer(color: .yellow) {
                Image(systemName: "waveform.slash")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hex 앱이 실행 중이지 않습니다")
                        .font(.subheadline.weight(.semibold))
                    Text("녹음을 시작하려면 Hex를 실행하고 마이크·화면 녹화 권한을 허용해 주세요.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Hex 실행", action: onOpenHex)
                    .buttonStyle(.borderedProminent)
                Button("다시 확인", action: onRefresh)
                    .buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder
    private func bannerContainer<Content: View>(color: Color, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            content()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(color.opacity(0.12))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}
