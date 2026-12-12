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
            bannerContainer {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("녹음하려면 Hex를 설치하세요")
                        .font(.subheadline.weight(.semibold))
                    Text("설치 명령을 복사해 터미널에서 실행하세요.")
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
            bannerContainer {
                Image(systemName: "waveform.slash")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hex 앱이 실행 중이지 않습니다")
                        .font(.subheadline.weight(.semibold))
                    Text("Hex에서 마이크와 화면 녹화 권한을 허용하세요.")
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
    private func bannerContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            content()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}
