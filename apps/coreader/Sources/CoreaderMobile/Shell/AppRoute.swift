import CoreaderUI
import Foundation

/// A screen pushed on a section's stack. One `NavigationStack` per tab or detail pane holds
/// a list of these (`AppModel.paths`), so links and debug routes can set it.
enum AppRoute: Hashable {
    case book(String)
    case article(ArticleRoute)
    /// A Mastisk note, by id.
    case note(Int)
    /// The open Ask thread (`AskSession`), pushed on the Ask tab; regular width shows it in a column instead.
    case askThread
    /// A section opened from the More list.
    case section(AppSection)
    case roundtable(Int)
    case learningGoal(Int)
    case lesson(Int)
    case digestHistory
    case digestDay(String)
    case journalDay(String)
    case project(String)
    case person(String)
    case inventoryItem(String)
    case contentItem(String)
    case quote(String)
    case tweetThread(Int)
}
