import CoreaderUI
import SwiftUI

/// "Synced with <host> · 2 changes waiting", at the foot of the shelf in Mastisk library mode.
struct SyncStatusLine: View {
    let mirror: MirrorSync
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(mirror.phase == .offline ? palette.accent : palette.tertiary)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(mirror.statusLine)
                .font(Typo.ui(11.5))
                .foregroundStyle(palette.secondary)
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(palette.raised.opacity(0.9), in: Capsule())
        .overlay(Capsule().strokeBorder(palette.rule, lineWidth: 0.5))
        .padding(.bottom, 14)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(mirror.statusLine)
    }
}
