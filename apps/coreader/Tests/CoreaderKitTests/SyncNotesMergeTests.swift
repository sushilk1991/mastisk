import Foundation
import Testing
@testable import CoreaderKit

private func ann(
    _ id: String, note: String = "", quote: String = "Quote", color: HighlightColor = .yellow, tags: [String] = [],
    chapter: String? = nil, fraction: Double = 0.1, created: String = "2026-11-01T08:00:00Z", updated: String? = nil
) -> Annotation {
    Annotation(
        id: id, kind: .highlight, quote: quote, note: note, color: color, locator: Locator(fraction: fraction),
        chapter: chapter, tags: tags, createdAt: date(created), updatedAt: updated.map(date))
}

private func doc(_ annotations: [Annotation], preamble: String = "", trailer: String = "", interleaved: [String: String] = [:], front: [String] = []) -> NotesDocument {
    NotesDocument(
        bookID: "book-1", title: "A Book", annotations: annotations, preamble: preamble, trailer: trailer,
        interleaved: interleaved, extraFrontMatter: front)
}

private func byID(_ document: NotesDocument) -> [String: Annotation] {
    Dictionary(uniqueKeysWithValues: document.annotations.map { ($0.id, $0) })
}

/// What `merge(a, b)` and `merge(b, a)` must agree on: annotations (tags as sets), in id order.
private func normalized(_ document: NotesDocument) -> [Annotation] {
    document.annotations.map { var a = $0; a.tags.sort(); a.lineage.sort(); return a }.sorted { $0.id < $1.id }
}

@Suite struct NotesMergeTests {
    // MARK: Identity and sets of annotations

    @Test func identicalDocumentsMergeToThemselvesWithAnEmptyReport() {
        let a = doc([ann("a", note: "x"), ann("b")], preamble: "hi")
        let (merged, report) = NotesMerge.merge(current: a, other: a, base: nil)
        #expect(merged == a)
        #expect(report.isEmpty)
    }

    @Test func withoutABaseAnnotationsOnOneSideAreKept() {
        let current = doc([ann("a"), ann("b")])
        let other = doc([ann("b"), ann("c")])
        let (merged, report) = NotesMerge.merge(current: current, other: other, base: nil)
        #expect(Set(merged.annotations.map(\.id)) == ["a", "b", "c"])
        #expect(report == MergeReport(added: 1))
    }

    @Test func withABaseADeletionOnOneSideRemovesAnUntouchedAnnotation() {
        let base = doc([ann("a"), ann("b"), ann("c")])
        let current = doc([ann("a"), ann("c")])                // deleted b
        let other = doc([ann("a"), ann("b"), ann("c")])        // left everything alone
        for (c, o) in [(current, other), (other, current)] {
            let (merged, report) = NotesMerge.merge(current: c, other: o, base: base)
            #expect(merged.annotations.map(\.id).sorted() == ["a", "c"])
            #expect(report == MergeReport(removed: 1))
        }
    }

    @Test func aDeletionLosesToAnEditMadeOnTheOtherSide() {
        let base = doc([ann("a"), ann("b", note: "old")])
        let deleted = doc([ann("a")])
        let edited = doc([ann("a"), ann("b", note: "new thought", updated: "2026-11-05T10:00:00Z")])
        for (c, o) in [(deleted, edited), (edited, deleted)] {
            let (merged, report) = NotesMerge.merge(current: c, other: o, base: base)
            #expect(byID(merged)["b"]?.note == "new thought")
            #expect(report.removed == 0)
        }
        #expect(NotesMerge.merge(current: deleted, other: edited, base: base).report.added == 1)
    }

    @Test func anAnnotationNotInTheBaseIsAnAdditionNotSomeoneElsesDeletion() {
        let base = doc([ann("a")])
        let current = doc([ann("a"), ann("new")])
        let other = doc([ann("a")])
        let (merged, report) = NotesMerge.merge(current: current, other: other, base: base)
        #expect(merged.annotations.map(\.id).sorted() == ["a", "new"])
        #expect(report.removed == 0)
        // and the same from the other side
        #expect(NotesMerge.merge(current: other, other: current, base: base).merged.annotations.map(\.id).sorted() == ["a", "new"])
    }

    @Test func withoutABaseADeletionCannotBeTold_BothSidesKeepEverything() {
        let current = doc([ann("a")])
        let other = doc([ann("a"), ann("b")])
        #expect(NotesMerge.merge(current: current, other: other, base: nil).merged.annotations.map(\.id).sorted() == ["a", "b"])
    }

    // MARK: Fields of one annotation

    @Test func aSideEqualToTheBaseLosesToTheSideThatChanged() {
        let base = doc([ann("a", note: "n", color: .yellow, tags: ["x"], chapter: "One")])
        // Current changes the color (old timestamp); other changes tags, chapter and note (new timestamp).
        let current = doc([ann("a", note: "n", color: .pink, tags: ["x"], chapter: "One", updated: "2026-11-02T00:00:00Z")])
        let other = doc([ann("a", note: "n2", color: .yellow, tags: ["x", "y"], chapter: "Two", updated: "2026-11-09T00:00:00Z")])
        for (c, o) in [(current, other), (other, current)] {
            let (merged, report) = NotesMerge.merge(current: c, other: o, base: base)
            let a = byID(merged)["a"]!
            #expect(a.color == .pink)
            #expect(a.note == "n2")
            #expect(a.chapter == "Two")
            #expect(Set(a.tags) == ["x", "y"])
            #expect(a.updatedAt == date("2026-11-09T00:00:00Z"))
            #expect(report.fieldConflicts == 0)
            #expect(report.textConflictsKeptBoth == 0)
        }
    }

    @Test func whenBothChangeAScalarTheLaterUpdatedAtWins() {
        let base = doc([ann("a", color: .yellow)])
        let older = doc([ann("a", color: .pink, updated: "2026-11-02T00:00:00Z")])
        let newer = doc([ann("a", color: .blue, updated: "2026-11-03T00:00:00Z")])
        for (c, o) in [(older, newer), (newer, older)] {
            for useBase in [true, false] {
                let (merged, report) = NotesMerge.merge(current: c, other: o, base: useBase ? base : nil)
                #expect(byID(merged)["a"]?.color == .blue)
                #expect(report.fieldConflicts == 1)
            }
        }
    }

    @Test func aMissingUpdatedAtCountsAsCreatedAt() {
        // Neither side was ever stamped by Coreader; the later createdAt reads as the later edit.
        let a = doc([ann("a", color: .pink, created: "2026-11-01T00:00:00Z")])
        let b = doc([ann("a", color: .blue, created: "2026-11-02T00:00:00Z")])
        #expect(byID(NotesMerge.merge(current: a, other: b, base: nil).merged)["a"]?.color == .blue)
        // A stamped side beats an unstamped one whose createdAt is older than the stamp.
        let stamped = doc([ann("a", color: .green, created: "2026-11-01T00:00:00Z", updated: "2026-11-20T00:00:00Z")])
        #expect(byID(NotesMerge.merge(current: b, other: stamped, base: nil).merged)["a"]?.color == .green)
    }

    @Test func tagsAreAUnionMinusWhatEitherSideRemovedSinceTheBase() {
        let base = doc([ann("a", tags: ["keep", "drop", "old"])])
        let current = doc([ann("a", tags: ["keep", "old", "mine"])])     // removed drop, added mine
        let other = doc([ann("a", tags: ["keep", "drop", "theirs"])])    // removed old, added theirs
        let (merged, _) = NotesMerge.merge(current: current, other: other, base: base)
        #expect(Set(byID(merged)["a"]!.tags) == ["keep", "mine", "theirs"])
        #expect(Set(byID(NotesMerge.merge(current: current, other: other, base: nil).merged)["a"]!.tags) == ["keep", "drop", "old", "mine", "theirs"])
    }

    // MARK: Text kept

    @Test func aNoteBothSidesChangedKeepsBothTextsWithAMarker() {
        let base = doc([ann("a", note: "original")])
        let current = doc([ann("a", note: "from the Mac", updated: "2026-11-02T00:00:00Z")])
        let other = doc([ann("a", note: "from the phone", updated: "2026-11-03T00:00:00Z")])
        let (merged, report) = NotesMerge.merge(current: current, other: other, base: base)
        let note = byID(merged)["a"]!.note
        #expect(note == "from the phone\n\n*(other device, 2026-11-02T00:00:00Z)*\nfrom the Mac")
        #expect(report.textConflictsKeptBoth == 1)
        #expect(report.fieldConflicts == 0)
        // Same text whichever side is current: the newer edit leads.
        #expect(byID(NotesMerge.merge(current: other, other: current, base: base).merged)["a"]?.note == note)
        // The marker survives being written to Markdown and read back.
        let reread = NotesDocument.parse(merged.markdown())
        #expect(reread.annotations.first?.note == note)
    }

    @Test func aNoteOnlyOneSideChangedNeedsNoMarker() {
        let base = doc([ann("a", note: "original")])
        let changed = doc([ann("a", note: "changed")])
        let (merged, report) = NotesMerge.merge(current: base, other: changed, base: base)
        #expect(byID(merged)["a"]?.note == "changed")
        #expect(report.isEmpty, "taking the one changed side is not a conflict")
    }

    @Test func aNoteWhoseParagraphsAreAllInTheOtherIsNotDuplicated() {
        let short = doc([ann("a", note: "second paragraph")])
        let long = doc([ann("a", note: "first paragraph\n\nsecond paragraph")])
        for (c, o) in [(short, long), (long, short)] {
            let (merged, report) = NotesMerge.merge(current: c, other: o, base: nil)
            #expect(byID(merged)["a"]?.note == "first paragraph\n\nsecond paragraph")
            #expect(report.textConflictsKeptBoth == 0)
        }
    }

    @Test func aTextThatIsOnlyASubstringOfTheOtherIsStillKept() {
        // "No" is inside "Not sure about this" but is a different thought, not a copy of it.
        let current = doc([ann("a", note: "Not sure about this")], preamble: "Not sure", trailer: "Notes", interleaved: ["a": "Nothing"])
        let other = doc([ann("a", note: "No")], preamble: "No", trailer: "Not", interleaved: ["a": "No"])
        for (c, o) in [(current, other), (other, current)] {
            let (merged, report) = NotesMerge.merge(current: c, other: o, base: nil)
            for text in [merged.preamble, merged.trailer, merged.interleaved["a"] ?? "", byID(merged)["a"]?.note ?? ""] {
                #expect(text.contains("*(other device"), "\(text)")
            }
            #expect(byID(merged)["a"]?.note.contains("Not sure about this") == true)
            #expect(byID(merged)["a"]?.note.hasSuffix("No") == true || byID(merged)["a"]?.note.hasPrefix("No\n") == true)
            #expect(report.textConflictsKeptBoth == 4)
        }
    }

    @Test func markerLinesDoNotCountAsContentWhenLookingForParagraphs() {
        #expect(NotesParagraphs.of("A\n\n*(other device, 2026-11-02T00:00:00Z)*\nB1\nB2\n\nC") == ["A", "B1\nB2", "C"])
        #expect(NotesParagraphs.contains("A\n\n*(other device)*\nB", "B"))
        #expect(!NotesParagraphs.contains("A\n\nB", "A\n\nB\n\nC"))
        #expect(!NotesParagraphs.contains("Not sure", "No"))
        #expect(!NotesParagraphs.contains("anything", ""))
    }

    @Test func clearingANoteOnOneSideNeverErasesTheOther() {
        let base = doc([ann("a", note: "keep me")])
        let cleared = doc([ann("a", note: "", updated: "2026-11-09T00:00:00Z")])
        let edited = doc([ann("a", note: "keep me, edited", updated: "2026-11-02T00:00:00Z")])
        #expect(byID(NotesMerge.merge(current: cleared, other: edited, base: base).merged)["a"]?.note == "keep me, edited")
    }

    // MARK: The rest of the file

    @Test func preambleTrailerAndInterleavedTextFollowTheSameThreeWayRule() {
        let base = doc([ann("a")], preamble: "intro", trailer: "end", interleaved: ["a": "between"])
        let current = doc([ann("a")], preamble: "intro, edited here", trailer: "end", interleaved: ["a": "between"])
        let other = doc([ann("a")], preamble: "intro", trailer: "end\n\n## Summary\nmine", interleaved: ["a": "between, and more"])
        let (merged, report) = NotesMerge.merge(current: current, other: other, base: base)
        #expect(merged.preamble == "intro, edited here")
        #expect(merged.trailer == "end\n\n## Summary\nmine")
        #expect(merged.interleaved["a"] == "between, and more")
        #expect(report.textConflictsKeptBoth == 0)
    }

    @Test func textBothSidesChangedKeepsCurrentAndAppendsTheOther() {
        let base = doc([], preamble: "intro", trailer: "end")
        let current = doc([], preamble: "intro A", trailer: "end A", interleaved: ["a": "mine"])
        var other = doc([], preamble: "intro B", trailer: "end B", interleaved: ["a": "theirs"])
        other.updated = date("2026-11-09T00:00:00Z")
        let (merged, report) = NotesMerge.merge(current: current, other: other, base: base)
        let marker = "\n\n*(other device, 2026-11-09T00:00:00Z)*\n"
        #expect(merged.preamble == "intro A" + marker + "intro B")
        #expect(merged.trailer == "end A" + marker + "end B")
        #expect(merged.interleaved["a"] == "mine" + marker + "theirs")
        #expect(report.textConflictsKeptBoth == 3)
    }

    @Test func textUnderADroppedAnnotationIsNotLost() {
        let base = doc([ann("a"), ann("b")], interleaved: ["b": "my own words under b"])
        let current = doc([ann("a")], interleaved: ["b": "my own words under b"])
        let other = base
        let (merged, _) = NotesMerge.merge(current: current, other: other, base: base)
        #expect(merged.annotations.map(\.id) == ["a"])
        #expect(merged.markdown().contains("my own words under b"))
    }

    @Test func frontMatterIsMergedPerKeyAndConflictsBecomeComments() {
        let base = doc([], front: ["tags: [a]", "aliases:", "  - Old"])
        let current = doc([], front: ["tags: [a, mine]", "aliases:", "  - Old"])
        let other = doc([], front: ["tags: [a, theirs]", "aliases:", "  - Old", "cssclass: wide"])
        let (merged, report) = NotesMerge.merge(current: current, other: other, base: base)
        #expect(merged.extraFrontMatter == ["tags: [a, mine]", "# (other device) tags: [a, theirs]", "aliases:", "  - Old", "cssclass: wide"])
        #expect(report.textConflictsKeptBoth == 1)
        // Still valid: the comment is kept as an unrecognised line and the keys parse as before.
        let reread = NotesDocument.parse(merged.markdown())
        #expect(reread.extraFrontMatter == merged.extraFrontMatter)
    }

    @Test func aFrontMatterKeyChangedOnOneSideOnlyTakesThatChange() {
        let base = doc([], front: ["tags: [a]", "cssclass: wide"])
        let current = doc([], front: ["tags: [a]"])                       // deleted cssclass
        let other = doc([], front: ["tags: [a, b]", "cssclass: wide"])    // changed tags
        let (merged, _) = NotesMerge.merge(current: current, other: other, base: base)
        #expect(merged.extraFrontMatter == ["tags: [a, b]"])
    }

    // MARK: Idempotence and commutativity

    private static func scenarios() -> [(String, NotesDocument, NotesDocument, NotesDocument)] {
        let base = doc(
            [ann("a", note: "a0", tags: ["t"]), ann("b", note: "b0"), ann("c", note: "c0", color: .green)],
            preamble: "intro", trailer: "end", interleaved: ["a": "between"], front: ["tags: [x]"])
        let mac = doc(
            [ann("a", note: "a mac", tags: ["t", "m"], updated: "2026-11-02T00:00:00Z"), ann("b", note: "b0"),
             ann("c", note: "c0", color: .pink, updated: "2026-11-02T00:00:00Z"), ann("m", note: "only mac")],
            preamble: "intro mac", trailer: "end", interleaved: ["a": "between mac"], front: ["tags: [x, mac]"])
        let phone = doc(
            [ann("a", note: "a phone", tags: ["t", "p"], updated: "2026-11-03T00:00:00Z"),
             ann("c", note: "c0", color: .blue, updated: "2026-11-03T00:00:00Z"), ann("p", note: "only phone")],
            preamble: "intro phone", trailer: "end phone", interleaved: ["a": "between"], front: ["tags: [x, phone]"])
        return [("conflict", base, mac, phone)]
    }

    @Test(arguments: [true, false])
    func mergingTheResultAgainChangesNothing(useBase: Bool) {
        for (name, base, mac, phone) in Self.scenarios() {
            let b = useBase ? base : nil
            let result = NotesMerge.merge(current: mac, other: phone, base: b).merged
            for (c, o) in [(result, mac), (result, phone), (mac, result), (phone, result), (result, result)] {
                let again = NotesMerge.merge(current: c, other: o, base: b).merged
                #expect(again.annotations.count == result.annotations.count, "\(name)")
                #expect(normalized(again) == normalized(result), "\(name) base=\(useBase)")
                #expect(again.preamble == result.preamble, "\(name)")
                #expect(again.trailer == result.trailer, "\(name)")
                #expect(again.interleaved == result.interleaved, "\(name)")
                #expect(again.extraFrontMatter == result.extraFrontMatter, "\(name)")
            }
        }
    }

    @Test(arguments: [true, false])
    func swappingCurrentAndOtherKeepsTheSameAnnotations(useBase: Bool) {
        for (name, base, mac, phone) in Self.scenarios() {
            let b = useBase ? base : nil
            let one = NotesMerge.merge(current: mac, other: phone, base: b)
            let two = NotesMerge.merge(current: phone, other: mac, base: b)
            #expect(normalized(one.merged) == normalized(two.merged), "\(name) base=\(useBase)")
            // Document-level text: both versions' words are in both results.
            for text in ["intro mac", "intro phone"] {
                #expect(one.merged.preamble.contains(text) && two.merged.preamble.contains(text))
            }
        }
    }

    @Test func aTieInEditTimeStillPicksTheSameWinnerEitherWay() {
        let a = doc([ann("a", note: "A", color: .pink, tags: ["x"])])
        let b = doc([ann("a", note: "B", color: .blue, tags: ["y"])])
        let one = NotesMerge.merge(current: a, other: b, base: nil).merged
        let two = NotesMerge.merge(current: b, other: a, base: nil).merged
        #expect(byID(one)["a"]?.color == byID(two)["a"]?.color)
        #expect(byID(one)["a"]?.note == byID(two)["a"]?.note)
        // And merging the result with the loser again keeps the winner.
        #expect(normalized(NotesMerge.merge(current: one, other: a, base: nil).merged) == normalized(one))
        #expect(normalized(NotesMerge.merge(current: one, other: b, base: nil).merged) == normalized(one))
    }

    @Test func aMergedDocumentSurvivesBeingWrittenAndReadBack() {
        for (_, base, mac, phone) in Self.scenarios() {
            let merged = NotesMerge.merge(current: mac, other: phone, base: base).merged
            let reread = NotesDocument.parse(merged.markdown())
            #expect(normalized(reread) == normalized(merged))
        }
    }
}

// MARK: - Lineage, kept quotes and images

private func edited(_ annotation: Annotation, at time: String, _ change: (inout Annotation) -> Void) -> Annotation {
    var next = annotation
    change(&next)
    next.updatedAt = date(time)
    next.recordAncestor(annotation)
    return next
}

@Suite struct NotesMergeLineageTests {
    let v1 = ann("a", note: "first draft", tags: ["x"], created: "2026-11-01T08:00:00Z")

    @Test func aOneSidedEditMergesCleanlyWhateverTheClocksSay() {
        // The phone's stale copy carries a LATER stamp than the Mac's real edit (skewed clock).
        let mac = edited(v1, at: "2026-11-02T00:00:00Z") { $0.note = "second draft"; $0.color = .pink }
        let stale = edited(v1, at: "2026-11-09T00:00:00Z") { _ in }
        #expect(stale.contentHash == v1.contentHash)
        for (c, o) in [(mac, stale), (stale, mac), (mac, v1), (v1, mac)] {
            let (merged, report) = NotesMerge.merge(current: doc([c]), other: doc([o]), base: nil)
            let a = byID(merged)["a"]!
            #expect(a.note == "second draft" && a.color == .pink)
            #expect(report.isEmpty, "no conflict, no marker: \(report)")
            #expect(!a.note.contains("other device"))
        }
    }

    @Test func aLongerChainStillDescends() {
        let v2 = edited(v1, at: "2026-11-02T00:00:00Z") { $0.note = "two" }
        let v3 = edited(v2, at: "2026-11-03T00:00:00Z") { $0.note = "three" }
        #expect(v3.lineage == [v1.contentHash, v2.contentHash])
        for (c, o) in [(v3, v2), (v2, v3), (v3, v1), (v1, v3)] {
            let (merged, report) = NotesMerge.merge(current: doc([c]), other: doc([o]), base: nil)
            #expect(byID(merged)["a"]?.note == "three")
            #expect(report.isEmpty)
        }
    }

    @Test func editsMadeApartAreBothKept() {
        let mac = edited(v1, at: "2026-11-02T00:00:00Z") { $0.note = "mac thought"; $0.color = .pink }
        let phone = edited(v1, at: "2026-11-03T00:00:00Z") { $0.note = "phone thought"; $0.color = .blue }
        for (c, o) in [(mac, phone), (phone, mac)] {
            let (merged, report) = NotesMerge.merge(current: doc([c]), other: doc([o]), base: nil)
            let a = byID(merged)["a"]!
            #expect(a.note == "phone thought\n\n*(other device, 2026-11-02T00:00:00Z)*\nmac thought")
            #expect(a.color == .blue)
            #expect(report.textConflictsKeptBoth == 1)
        }
    }

    @Test func aHandEditLeavesNoTraceSoItIsKeptBesideTheAppEdit() {
        var hand = v1                      // typed in another editor: same comment, new text, no stamp
        hand.note = "typed by hand"
        let app = edited(v1, at: "2026-11-02T00:00:00Z") { $0.note = "typed in the app" }
        for (c, o) in [(app, hand), (hand, app)] {
            let note = byID(NotesMerge.merge(current: doc([c]), other: doc([o]), base: nil).merged)["a"]!.note
            #expect(note.contains("typed by hand") && note.contains("typed in the app"))
        }
    }

    @Test func aMergedResultMergedAgainWithEitherInputIsANoOp() {
        let mac = edited(v1, at: "2026-11-02T00:00:00Z") { $0.note = "mac thought"; $0.tags = ["x", "m"] }
        let phone = edited(v1, at: "2026-11-03T00:00:00Z") { $0.note = "phone thought"; $0.quote = "A different quote"; $0.tags = ["x", "p"] }
        let result = NotesMerge.merge(current: doc([mac]), other: doc([phone]), base: nil).merged
        for (c, o) in [(result, doc([mac])), (result, doc([phone])), (doc([mac]), result), (doc([phone]), result), (result, result)] {
            let (again, report) = NotesMerge.merge(current: c, other: o, base: nil)
            #expect(again.annotations == result.annotations)
            #expect(report.textConflictsKeptBoth == 0 && report.fieldConflicts == 0)
        }
        // Order of arrival does not matter either.
        let reverse = NotesMerge.merge(current: doc([phone]), other: doc([mac]), base: nil).merged
        #expect(normalized(reverse).map(\.note) == normalized(result).map(\.note))
        #expect(normalized(reverse).map(\.quote) == normalized(result).map(\.quote))
    }

    @Test func withoutLineageTheParagraphRuleStillMakesRemergingANoOp() {
        // After an older app rewrote the file: no stamps, no lineage anywhere.
        let mac = ann("a", note: "mac thought", color: .pink, created: "2026-11-01T08:00:00Z")
        var phone = ann("a", note: "phone thought", color: .blue, created: "2026-11-01T08:00:00Z")
        phone.quote = "Phone quote"
        var result = NotesMerge.merge(current: doc([mac]), other: doc([phone]), base: nil).merged
        result.annotations[0].lineage = []
        result.annotations[0].updatedAt = nil
        for other in [mac, phone] {
            var again = NotesMerge.merge(current: result, other: doc([other]), base: nil).merged
            again.annotations[0].lineage = []
            #expect(again.annotations == result.annotations, "\(again.annotations[0].note)")
        }
    }

    @Test func lineageIsCappedAtTwelveKeepingTheNewest() {
        var a = v1
        var hashes: [String] = []
        for n in 1...20 {
            hashes.append(a.contentHash)
            a = edited(a, at: "2026-11-02T00:00:00Z") { $0.note = "draft \(n)" }
        }
        #expect(a.lineage.count == Annotation.lineageLimit)
        #expect(a.lineage == Array(hashes.suffix(12)))
        let merged = NotesMerge.merge(current: doc([a]), other: doc([edited(a, at: "2026-11-05T00:00:00Z") { $0.note = "x" }]), base: nil).merged
        #expect(merged.annotations[0].lineage.count <= Annotation.lineageLimit)
        #expect(merged.annotations[0].note == "x")
    }

    @Test func aLoserQuoteMovesIntoTheNoteAndIsNotTakenForTheQuote() {
        let older = Annotation(id: "a", kind: .highlight, quote: "The older\nquote", note: "my note", locator: Locator(fraction: 0.1),
                               createdAt: date("2026-11-01T08:00:00Z"), updatedAt: date("2026-11-02T00:00:00Z"))
        let newer = Annotation(id: "a", kind: .highlight, quote: "The newer quote", note: "my note", locator: Locator(fraction: 0.1),
                               createdAt: date("2026-11-01T08:00:00Z"), updatedAt: date("2026-11-03T00:00:00Z"))
        for (c, o) in [(older, newer), (newer, older)] {
            let (merged, report) = NotesMerge.merge(current: doc([c]), other: doc([o]), base: nil)
            let a = byID(merged)["a"]!
            #expect(a.quote == "The newer quote")
            #expect(a.note == "my note\n\n*(other device, 2026-11-02T00:00:00Z, quote)*\n> The older\n> quote")
            #expect(report.textConflictsKeptBoth == 1)

            // Through the Markdown file and back: same quote, same note, same bytes again.
            let markdown = merged.markdown()
            let reread = NotesDocument.parse(markdown)
            #expect(reread.annotations[0].quote == "The newer quote")
            #expect(reread.annotations[0].note == a.note)
            #expect(reread.markdown() == markdown)

            // Without lineage (an older app rewrote the file) merging again adds nothing.
            var stripped = reread
            stripped.annotations[0].lineage = []
            #expect(NotesMerge.merge(current: stripped, other: doc([older]), base: nil).merged.annotations[0].note == a.note)
        }
    }

    @Test func aLoserQuoteIsKeptEvenWhenTheWinnerHasNoNote() {
        let older = Annotation(id: "a", kind: .highlight, quote: "Old", locator: Locator(fraction: 0.1), createdAt: date("2026-11-01T08:00:00Z"), updatedAt: date("2026-11-02T00:00:00Z"))
        let newer = Annotation(id: "a", kind: .highlight, quote: "New", locator: Locator(fraction: 0.1), createdAt: date("2026-11-01T08:00:00Z"), updatedAt: date("2026-11-03T00:00:00Z"))
        let merged = NotesMerge.merge(current: doc([older]), other: doc([newer]), base: nil).merged
        #expect(merged.annotations[0].note == "*(other device, 2026-11-02T00:00:00Z, quote)*\n> Old")
        let reread = NotesDocument.parse(merged.markdown())
        #expect(reread.annotations[0].quote == "New")
        #expect(reread.annotations[0].note == merged.annotations[0].note)
    }

    @Test func aLoserAssetStaysReferencedInTheNote() {
        func image(_ asset: String, updated: String) -> Annotation {
            Annotation(id: "i", kind: .image, quote: "Figure 3", locator: Locator(page: 2, fraction: 0.3), asset: asset,
                       createdAt: date("2026-11-01T08:00:00Z"), updatedAt: date(updated))
        }
        let older = image("figure 3.png", updated: "2026-11-02T00:00:00Z")
        let newer = image("figure-3-b.png", updated: "2026-11-03T00:00:00Z")
        for (c, o) in [(older, newer), (newer, older)] {
            let (merged, report) = NotesMerge.merge(current: doc([c]), other: doc([o]), base: nil)
            let a = byID(merged)["i"]!
            #expect(a.asset == "figure-3-b.png")
            #expect(a.note == "*(other device, 2026-11-02T00:00:00Z, image)*\n![](assets/figure%203.png)")
            #expect(report.textConflictsKeptBoth == 1)

            let markdown = merged.markdown()
            let reread = NotesDocument.parse(markdown)
            #expect(reread.annotations[0].asset == "figure-3-b.png", "the note's image line is not taken for the asset")
            #expect(reread.annotations[0].quote == "Figure 3")
            #expect(reread.annotations[0].note == a.note)
            #expect(reread.markdown() == markdown)
        }
    }

    @Test func aQuoteChangedOnOneSideOnlyIsNotAConflictWithABase() {
        let base = doc([ann("a", note: "n", quote: "Original")])
        let changed = doc([ann("a", note: "n", quote: "Fixed typo")])
        let (merged, report) = NotesMerge.merge(current: base, other: changed, base: base)
        #expect(byID(merged)["a"]?.quote == "Fixed typo")
        #expect(byID(merged)["a"]?.note == "n")
        #expect(report.isEmpty)
    }
}

// MARK: - Repeated ids (a block copied in an editor)

@Suite struct NotesMergeRepeatedIDTests {
    private let original = ann("d", note: "the original note", quote: "Original quote", fraction: 0.2)
    private let pasted = ann("d", note: "an edited copy", quote: "Copy quote", tags: ["copy"], fraction: 0.2)

    private func texts(_ document: NotesDocument) -> Set<String> {
        Set(document.annotations.flatMap { [$0.quote, $0.note] }.filter { !$0.isEmpty })
    }

    @Test func aRepeatedBlockOnTheOtherSideIsKept() {
        let current = doc([original])
        let other = doc([original, pasted])
        let (merged, report) = NotesMerge.merge(current: current, other: other, base: nil)
        #expect(merged.annotations.count == 2)
        #expect(Set(merged.annotations.map(\.id)).count == 2, "ids are unique again")
        #expect(texts(merged).isSuperset(of: ["the original note", "Original quote", "an edited copy", "Copy quote"]))
        #expect(report.added == 1)
        // It survives the file: the parsed Markdown has both blocks.
        #expect(texts(NotesDocument.parse(merged.markdown())).isSuperset(of: ["an edited copy", "Copy quote"]))
    }

    @Test func aRepeatedBlockOnTheCurrentSideIsKept() {
        let merged = NotesMerge.merge(current: doc([original, pasted]), other: doc([original]), base: nil).merged
        #expect(merged.annotations.count == 2)
        #expect(texts(merged).isSuperset(of: ["an edited copy", "Copy quote", "the original note"]))
    }

    @Test func theCopyIsKeptWhetherOrNotThePairIsInTheBase() {
        let base = doc([original])
        let merged = NotesMerge.merge(current: doc([original]), other: doc([original, pasted]), base: base).merged
        #expect(texts(merged).contains("an edited copy"))
    }

    @Test func differentCopiesOnBothSidesAreAllKept() {
        var other = pasted
        other.note = "a different edit of the copy"
        let merged = NotesMerge.merge(current: doc([original, pasted]), other: doc([original, other]), base: nil).merged
        #expect(merged.annotations.count == 3)
        #expect(texts(merged).isSuperset(of: ["an edited copy", "a different edit of the copy", "the original note"]))
    }

    @Test func theSameCopyOnBothSidesIsNotDuplicated() {
        let both = doc([original, pasted])
        let (merged, report) = NotesMerge.merge(current: both, other: both, base: nil)
        #expect(merged.annotations.count == 2)
        #expect(report.isEmpty)
        #expect(merged.annotations == NotesMerge.uniqueIDs(both).annotations)
    }

    @Test func twoIdenticalCopiesStayTwoAnnotations() {
        let merged = NotesMerge.merge(current: doc([original, original, original]), other: doc([original]), base: nil).merged
        #expect(merged.annotations.count == 3)
        #expect(Set(merged.annotations.map(\.id)).count == 3)
    }

    @Test func theDerivedIDIsStableAndLooksLikeAnID() {
        let one = NotesMerge.uniqueIDs(doc([original, pasted]))
        let two = NotesMerge.uniqueIDs(doc([original, pasted]))
        #expect(one.annotations.map(\.id) == two.annotations.map(\.id))
        #expect(one.annotations[0].id == "d")
        let derived = one.annotations[1].id
        #expect(derived != "d" && derived.count == 12 && derived.allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }

    @Test func mergingTheResultAgainWithEitherInputChangesNothing() {
        let current = doc([original])
        let other = doc([original, pasted])
        let result = NotesMerge.merge(current: current, other: other, base: nil).merged
        for (c, o) in [(result, current), (result, other), (current, result), (other, result), (result, result)] {
            let (again, report) = NotesMerge.merge(current: c, other: o, base: nil)
            #expect(normalized(again) == normalized(result))
            #expect(report.textConflictsKeptBoth == 0 && report.fieldConflicts == 0)
        }
        // And once the file has been written and read back, the copy has its own id for good.
        let reread = NotesDocument.parse(result.markdown())
        #expect(Set(reread.annotations.map(\.id)).count == 2)
        #expect(normalized(NotesMerge.merge(current: reread, other: other, base: nil).merged) == normalized(reread))
    }

    @Test func textTypedAroundTheCopiesIsKept() {
        let md = NotesDocument(bookID: "book-1", title: "A Book", annotations: [original, pasted]).markdown()
        let link = "(" + DeepLink.annotation(bookID: "book-1", annotationID: "d").url.absoluteString + ")"
        let parts = md.components(separatedBy: link)
        #expect(parts.count == 3)
        let typed = parts[0] + link + "\n\nTyped after the original.\n" + parts[1] + link + "\n\nTyped after the copy.\n" + parts[2]
        let other = NotesDocument.parse(typed)
        #expect(other.annotations.count == 2)

        let merged = NotesMerge.merge(current: doc([original]), other: other, base: nil).merged
        let markdown = merged.markdown()
        #expect(markdown.contains("Typed after the original."))
        #expect(markdown.contains("Typed after the copy."))
        #expect(markdown.contains("an edited copy") && markdown.contains("Copy quote"))
    }
}
