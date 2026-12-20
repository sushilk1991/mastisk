import SwiftUI

extension View {
    /// For a sheet that shows text with links (a note, a chat): when a link opens a page
    /// (`AppModel.open`), the sheet closes so the page is not left behind it.
    func dismissesOnNavigation() -> some View { modifier(DismissesOnNavigation()) }
}

private struct DismissesOnNavigation: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.onChange(of: app.navigationTick) { _, _ in dismiss() }
    }
}
