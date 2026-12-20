import CoreaderUI
import SwiftUI
import UIKit

/// The few taps of feedback the learning screens use. Each is a no-op on a device without a
/// Taptic Engine.
@MainActor
enum Haptics {
    static func tick() { UISelectionFeedbackGenerator().selectionChanged() }
    static func commit() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
}

extension DynamicTypeSize {
    /// One step larger than the person's setting, so reading text sits a size above the
    /// interface; accessibility sizes are left as they are.
    var oneLarger: DynamicTypeSize {
        guard !isAccessibilitySize else { return self }
        let all = DynamicTypeSize.allCases
        guard let index = all.firstIndex(of: self), index + 1 < all.count, !all[index + 1].isAccessibilitySize else { return self }
        return all[index + 1]
    }
}

extension View {
    /// Reading text, a step above the interface text.
    func readingSize() -> some View { modifier(ReadingSize()) }
}

private struct ReadingSize: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size
    func body(content: Content) -> some View { content.dynamicTypeSize(size.oneLarger) }
}

/// A pill-shaped, full-width prominent button: the one primary action of a card.
struct PrimaryButtonStyle: ButtonStyle {
    let fill: Color
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typo.ui(17, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(fill.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4), in: Capsule())
    }
}
