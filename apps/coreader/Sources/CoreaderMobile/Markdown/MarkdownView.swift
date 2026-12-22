import CoreaderKit
import CoreaderUI
import SwiftUI

/// Mastisk text on the phone (articles, notes, the digest, Ask answers), with its links followed
/// inside the app. The drawing is `MarkdownBlocksView`, shared with the Mac.
struct MarkdownView: View {
    let markdown: String
    /// False in a preview of text being edited: a link must not leave the editor.
    let followsLinks: Bool

    init(markdown: String, followsLinks: Bool = true) {
        self.markdown = markdown
        self.followsLinks = followsLinks
    }

    /// The text comes from web pages and from a model that read them, so a link in it is only
    /// followed when `LinkTarget` knows it (a book, an article, a web or mail address), never
    /// another app's scheme.
    var body: some View {
        MarkdownBlocksView(markdown: markdown)
            .followsLinks(followsLinks)
    }
}

extension View {
    /// Taps on links in this view's text go through `AppModel.follow`: pages push on the screen
    /// being read, web addresses open in the in-app browser. Text comes from web pages and from
    /// a model that read them, so only what `LinkTarget` knows is followed, never another app's scheme.
    func followsLinks(_ enabled: Bool = true) -> some View { modifier(LinkFollower(enabled: enabled)) }
}

private struct LinkFollower: ViewModifier {
    let enabled: Bool
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            guard let target = LinkTarget.parse(url.absoluteString) else { return .discarded }
            if enabled { app.follow(target) }
            return .handled
        })
    }
}
