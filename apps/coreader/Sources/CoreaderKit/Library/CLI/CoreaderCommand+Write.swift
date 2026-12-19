import Foundation

/// The commands that change the library: `note add|edit|rm` and `book set`. Every change
/// goes through `NotesStore` / `LibraryStore`, the same code the app writes with, so the
/// files keep their shape and `updatedAt` is stamped.
extension CoreaderCommand {
    // MARK: - note

    func note(_ args: [String], _ out: inout Output) throws {
        guard let verb = args.first, ["add", "edit", "rm", "removed", "forget"].contains(verb) else {
            throw Failure.usage(
                args.first.map { "Unknown note command '\($0)'. Use add, edit, rm, removed or forget." } ?? "Which note command? Use add, edit, rm, removed or forget.",
                command: "note")
        }
        let rest = Array(args.dropFirst())
        switch verb {
        case "add": try noteAdd(rest, &out)
        case "edit": try noteEdit(rest, &out)
        case "removed": try notesRemoved(rest, &out)
        case "forget": try notesForget(rest, &out)
        default: try noteRemove(rest, &out)
        }
    }

    private struct NoteResult: Encodable {
        var book: BookReference
        var annotation: AnnotationRecord
    }

    private func noteAdd(_ args: [String], _ out: inout Output) throws {
        let parsed = try Arguments(
            args, command: "note", flags: ["--json"], options: ["--quote", "--note", "--page", "--chapter", "--tag", "--color"])
        try parsed.expectPositionals(1...Int.max, missing: "Which book? Give an id, a slug or part of a title.")
        let quote = Self.trimmed(parsed.value("--quote") ?? "")
        let text = try noteText(parsed) ?? ""
        guard !quote.isEmpty || !text.isEmpty else {
            throw Failure.usage("Nothing to add. Give --quote (a highlight), --note, or both.", command: "note")
        }
        var page: Int?
        if let value = parsed.value("--page") {
            guard let number = Int(value), number >= 1 else {
                throw Failure.usage("--page takes a page number, counted from 1.", command: "note")
            }
            page = number
        }
        let color = try Self.color(parsed.value("--color")) ?? .yellow
        let entry = try resolve(parsed.positionals.joined(separator: " "))

        // Without a page the note belongs to the book as a whole and sorts first.
        var locator = Locator()
        if let page {
            let count = entry.book.pageCount ?? 0
            locator = Locator(page: page - 1, fraction: count > 1 ? min(Double(page - 1) / Double(count - 1), 1) : 0, label: "p. \(page)")
        }
        let annotation = Annotation(
            kind: quote.isEmpty ? .note : .highlight, quote: quote, note: text, color: color, locator: locator,
            chapter: NotesText.chapter(parsed.value("--chapter")), tags: Self.tags(parsed.values("--tag")))
        try notes.upsert(annotation, in: entry)
        try report(annotation.id, verb: "added", in: entry, parsed, &out)
    }

    private func noteEdit(_ args: [String], _ out: inout Output) throws {
        let parsed = try Arguments(args, command: "note", flags: ["--json"], options: ["--note", "--quote", "--color", "--tag"])
        let (reference, id) = try bookAndID(parsed, what: "Which note? Give the book and the note id (see `coreader notes <book> --json`).")
        let text = try noteText(parsed)
        let quote = parsed.value("--quote").map(Self.trimmed)
        let color = try Self.color(parsed.value("--color"))
        let tags = parsed.values("--tag").isEmpty ? nil : Self.tags(parsed.values("--tag"))
        guard text != nil || quote != nil || color != nil || tags != nil else {
            throw Failure.usage("Nothing to change. Give --note, --quote, --color or --tag.", command: "note")
        }
        let entry = try resolve(reference)
        let updated = try notes.update(id: id, in: entry) { annotation in
            if let text { annotation.note = text }
            if let quote { annotation.quote = quote }
            if let color { annotation.color = color }
            if let tags { annotation.tags = tags }
        }
        guard updated != nil else { throw Self.noteNotFound(id, in: entry) }
        try report(id, verb: "updated", in: entry, parsed, &out)
    }

    private func noteRemove(_ args: [String], _ out: inout Output) throws {
        let parsed = try Arguments(args, command: "note", flags: ["--json"])
        let (reference, id) = try bookAndID(parsed, what: "Which note? Give the book and the note id (see `coreader notes <book> --json`).")
        let entry = try resolve(reference)
        // `NotesStore.remove` ignores an unknown id; a typo should be an error here.
        guard try notes.load(entry).contains(where: { $0.id == id }) else { throw Self.noteNotFound(id, in: entry) }
        let count = try notes.remove(id: id, from: entry)
        let warning = RemovalRecord.growthWarning(count: count, book: entry.folder.lastPathComponent)
        if let warning { out.stderr = warning + "\n" }
        if parsed.has("--json") {
            struct Removed: Encodable { var book: BookReference; var removed: String; var removalCount: Int; var growthWarning: String? }
            out.stdout = try json(Removed(book: BookReference(entry), removed: id, removalCount: count, growthWarning: warning))
        } else {
            out.stdout = "removed\t\(id)\n"
        }
    }

    /// The removal records in the book's notes.md: what was removed and when.
    private func notesRemoved(_ args: [String], _ out: inout Output) throws {
        let parsed = try Arguments(args, command: "note", flags: ["--json"])
        try parsed.expectPositionals(1...Int.max, missing: "Which book? Give an id, a slug or part of a title.")
        let entry = try resolve(parsed.positionals.joined(separator: " "))
        let records = try notes.document(for: entry).removals
        let warning = RemovalRecord.growthWarning(count: records.count, book: entry.folder.lastPathComponent)
        if parsed.has("--json") {
            struct Record: Encodable { var id: String; var removedAt: Date }
            struct Listing: Encodable {
                var book: BookReference; var removalCount: Int; var growthWarning: String?; var removed: [Record]
            }
            out.stdout = try json(Listing(
                book: BookReference(entry), removalCount: records.count, growthWarning: warning,
                removed: records.map { Record(id: $0.id, removedAt: $0.at) }))
        } else if records.isEmpty {
            out.stderr = "No removed notes recorded for \"\(entry.book.title)\".\n"
        } else {
            out.stdout = records.map { "\($0.id)\t\(ISODate.string($0.at))\n" }.joined()
            out.stderr = "\(records.count) removed note\(records.count == 1 ? "" : "s") recorded for \"\(entry.book.title)\".\n"
        }
        if let warning, !parsed.has("--json") { out.stderr += warning + "\n" }
    }

    /// Forget removal records: the person's explicit choice, and the only way the count goes
    /// down. One id, or everything removed before a date; `--dry-run` only counts.
    private func notesForget(_ args: [String], _ out: inout Output) throws {
        let parsed = try Arguments(args, command: "note", flags: ["--json", "--dry-run"], options: ["--before"])
        let before = try parsed.value("--before").map { text -> Date in
            guard let date = ISODate.parse(text) else { throw Failure.usage("--before takes a date such as 2026-01-31.", command: "note") }
            return date
        }
        let what = "Which records? Give the book and a note id, or the book and --before <date>."
        var reference = "", id: String?
        if before == nil {
            let found = try bookAndID(parsed, what: what)
            (reference, id) = (found.book, found.id)
        } else {
            try parsed.expectPositionals(1...Int.max, missing: what)
            reference = parsed.positionals.joined(separator: " ")
        }
        let entry = try resolve(reference)
        let matches: (RemovalRecord) -> Bool = { record in
            id.map { record.id == $0 } ?? (before.map { record.at < $0 } ?? false)
        }
        let dryRun = parsed.has("--dry-run")
        let forgotten = dryRun
            ? try notes.document(for: entry).removals.filter(matches).map(\.id)
            : try notes.forgetRemovals(in: entry, where: matches)
        let consequence = "A device that still holds these notes and has not synced since can bring them back."
        let summary = forgotten.isEmpty
            ? "No matching removal records in \"\(entry.book.title)\"."
            : "\(dryRun ? "Would forget" : "Forgot") \(forgotten.count) removal record\(forgotten.count == 1 ? "" : "s") in \"\(entry.book.title)\". \(consequence)"
        if parsed.has("--json") {
            struct Forgotten: Encodable { var book: BookReference; var dryRun: Bool; var count: Int; var forgotten: [String]; var consequence: String }
            out.stdout = try json(Forgotten(book: BookReference(entry), dryRun: dryRun, count: forgotten.count, forgotten: forgotten, consequence: consequence))
        } else {
            out.stdout = forgotten.map { "\(dryRun ? "would forget" : "forgot")\t\($0)\n" }.joined()
            out.stderr = summary + "\n"
        }
    }

    /// Prints the annotation as stored, re-read so it shows what is on disk.
    private func report(_ id: String, verb: String, in entry: BookEntry, _ parsed: Arguments, _ out: inout Output) throws {
        guard let stored = try notes.load(entry).first(where: { $0.id == id }) else { throw Self.noteNotFound(id, in: entry) }
        let record = AnnotationRecord(stored, in: entry)
        out.stdout = parsed.has("--json")
            ? try json(NoteResult(book: BookReference(entry), annotation: record))
            : "\(verb)\t\(id)\t\(record.link)\n"
    }

    /// `<book words...> <id>`: the id is the last positional, so a book can be named
    /// with unquoted words as everywhere else.
    private func bookAndID(_ parsed: Arguments, what: String) throws -> (book: String, id: String) {
        try parsed.expectPositionals(2...Int.max, missing: what)
        return (parsed.positionals.dropLast().joined(separator: " "), parsed.positionals[parsed.positionals.count - 1])
    }

    /// The `--note` value; `-` reads standard input. Nil when the option is absent.
    private func noteText(_ parsed: Arguments) throws -> String? {
        guard let value = parsed.value("--note") else { return nil }
        guard value == "-" else { return Self.trimmed(value) }
        let text = Self.trimmed(readStandardInput())
        guard !text.isEmpty else { throw Failure.usage("--note - read nothing from standard input.", command: "note") }
        return text
    }

    private static func noteNotFound(_ id: String, in entry: BookEntry) -> Failure {
        Failure("No note with id \(id) in \"\(entry.book.title)\". List them with `coreader notes \(entry.folder.lastPathComponent) --json`.")
    }

    private static func color(_ text: String?) throws -> HighlightColor? {
        guard let text else { return nil }
        guard let color = HighlightColor(rawValue: text.lowercased()) else {
            let all = HighlightColor.allCases.map(\.rawValue)
            throw Failure.usage("Unknown color '\(text)'. Use \(all.dropLast().joined(separator: ", ")) or \(all[all.count - 1]).", command: "note")
        }
        return color
    }

    /// Blank entries dropped, repeats removed, order kept: `--tag ""` clears the tags.
    private static func tags(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.map { NotesText.singleLine($0) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - book

    func book(_ args: [String], _ out: inout Output) throws {
        guard args.first == "set" else {
            throw Failure.usage(
                args.first.map { "Unknown book command '\($0)'. Use set." } ?? "Which book command? Use set.", command: "book")
        }
        let parsed = try Arguments(Array(args.dropFirst()), command: "book", flags: ["--json"], options: ["--status", "--rating", "--tag"])
        try parsed.expectPositionals(1...Int.max, missing: "Which book? Give an id, a slug or part of a title.")

        var status: ReadingStatus?
        if let text = parsed.value("--status") {
            guard let known = Self.status(text) else {
                throw Failure.usage("Unknown status '\(text)'. Use to-read, reading or read.", command: "book")
            }
            status = known
        }
        // The outer optional says whether --rating was given; the inner one is `none`.
        var rating: Int??
        if let text = parsed.value("--rating") {
            if text.lowercased() == "none" {
                rating = .some(nil)
            } else if let stars = Int(text), (1...5).contains(stars) {
                rating = .some(stars)
            } else {
                throw Failure.usage("--rating takes a number from 1 to 5, or none.", command: "book")
            }
        }
        let tags = parsed.values("--tag").isEmpty ? nil : Self.tags(parsed.values("--tag"))
        guard status != nil || rating != nil || tags != nil else {
            throw Failure.usage("Nothing to change. Give --status, --rating or --tag.", command: "book")
        }

        var entry = try resolve(parsed.positionals.joined(separator: " "))
        if let status {
            // Same as the app's own status change.
            entry.book.status = status
            entry.book.finishedAt = status == .read ? (entry.book.finishedAt ?? Date()) : nil
        }
        if let rating { entry.book.rating = rating }
        if let tags { entry.book.tags = tags }
        try library.save(entry.book, in: entry.folder)

        if parsed.has("--json") {
            out.stdout = try json(BookRecord(entry, notes: nil))
        } else {
            let book = entry.book
            out.stdout = "updated\t\(entry.folder.lastPathComponent)\t\(Self.statusName(book.status))\t\(book.rating.map(String.init) ?? "-")\t\(book.tags.joined(separator: ","))\n"
        }
    }
}
