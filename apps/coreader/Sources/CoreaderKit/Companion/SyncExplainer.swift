import Foundation

/// What the Sync sheet tells the person, worked out from facts only. It says what is
/// known, never more: a change is "saved on this phone" until Mastisk has confirmed it, and
/// nothing here implies that anything was sent.
public struct SyncExplanation: Sendable, Equatable {
    public enum State: Sendable, Equatable { case neverTried, reachable, unreachable }
    public var state: State
    public var headline: String
    /// Plain facts, one per line.
    public var lines: [String]
    /// Things to check, only when Mastisk did not answer.
    public var troubleshooting: [String]
    /// Whether the address is the likely culprit and Settings is where to change it.
    public var offersSettings: Bool
}

public enum SyncExplainer {
    /// - Parameters:
    ///   - isReachable: nil until Mastisk has been tried in this run of the app.
    ///   - lastContact: the last time Mastisk answered, in this run.
    ///   - lastAttempt: the last time the phone tried to reach it, successful or not.
    ///   - address: how the address is shown ("host:port"), nil when none is set.
    public static func explain(isReachable: Bool?, pending: Int, failed: Int, lastContact: Date?,
                               lastAttempt: Date?, address: String?, now: Date) -> SyncExplanation {
        var lines: [String] = []
        var steps: [String] = []
        let state: SyncExplanation.State
        let headline: String

        switch isReachable {
        case nil:
            state = .neverTried
            headline = "Not tried yet."
            lines.append("Mastisk has not been contacted since the app opened.")
        case true?:
            state = .reachable
            headline = lastContact.map { "Mastisk answered \(HubAge.text(since: $0, now: now))." } ?? "Mastisk answered."
        case false?:
            state = .unreachable
            headline = "Mastisk did not answer."
            if let lastAttempt {
                lines.append("Tried \(HubAge.text(since: lastAttempt, now: now)); it failed.")
            } else {
                lines.append("The last try failed.")
            }
            if let lastContact {
                lines.append("It last answered \(HubAge.text(since: lastContact, now: now)).")
            } else {
                lines.append("It has not answered since the app opened.")
            }
            steps = [
                "Tailscale is switched on, on this phone.",
                "The Mac is awake and online.",
                "Mastisk is running on the Mac.",
                "The address below is the right one.",
            ]
        }

        if pending > 0 {
            let changes = pending == 1 ? "1 change is" : "\(pending) changes are"
            let them = pending == 1 ? "It is" : "They are"
            switch state {
            case .reachable:
                lines.append("\(changes) saved on this phone and will be sent automatically.")
            case .neverTried, .unreachable:
                lines.append("\(changes) saved on this phone and not yet in Mastisk. \(them) kept, even if the app is closed, and sent automatically when Mastisk answers.")
            }
        } else if failed == 0 {
            lines.append("No changes are waiting.")
        }
        if failed > 0 {
            let refused = failed == 1 ? "1 change was refused by Mastisk" : "\(failed) changes were refused by Mastisk"
            lines.append("\(refused). \(failed == 1 ? "It stays" : "They stay") saved here until you retry or discard \(failed == 1 ? "it" : "them").")
        }
        if let address { lines.append(state == .unreachable ? "Address tried: \(address)" : "Address: \(address)") }
        else { lines.append("No Mastisk address is set.") }

        return SyncExplanation(state: state, headline: headline, lines: lines, troubleshooting: steps,
                               offersSettings: state == .unreachable || address == nil)
    }

    /// "host" or "host:port": enough to recognise the address, without the path.
    public static func display(address url: URL) -> String {
        guard let host = url.host(percentEncoded: false)?.lowercased() else { return url.absoluteString }
        return url.port.map { "\(host):\($0)" } ?? host
    }
}

/// The main button on a book's page.
public enum ReadAction {
    public static func title(for book: Book) -> String {
        if book.status == .read { return "Read again" }
        return book.progress > 0 || book.location != nil ? "Continue reading" : "Start reading"
    }

    /// A finished book is read again from the top; any other opens where it was left.
    public static func startsFromTheTop(_ book: Book) -> Bool { book.status == .read }
}
