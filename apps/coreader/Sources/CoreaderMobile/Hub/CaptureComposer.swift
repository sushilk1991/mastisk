import CoreaderKit
import CoreaderUI
import SwiftUI

/// One input for a thought. Before sending it says what will happen to the text; after, what it
/// became, with a way to open it and to change it. Offline, it is kept on the phone and listed
/// as waiting.
struct CaptureView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var text = ""
    /// nil: Mastisk decides.
    @State private var picked: HubCaptureKind?
    @State private var due: String?
    @State private var preview: HubCapturePreview?
    @State private var isSending = false
    @State private var sent: Sent?
    @State private var waiting: [HubInboxRow] = []
    @State private var journalDay: String?
    @FocusState private var focused: Bool

    /// What the card after sending shows.
    private enum Sent {
        case filed(CaptureReceipt)
        case queued(text: String)
        case changed(to: HubCaptureKind)
        case problem(String)
    }

    private var today: String { TodoDay.string(Date()) }
    private var isOffline: Bool { app.hubStatus?.isReachable == false }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch sent {
                    case .filed(let receipt): receiptCard(receipt)
                    case .queued(let queuedText): queuedCard(queuedText)
                    case .changed(let kind): changedCard(kind)
                    case .problem, nil: composer
                    }
                    if !waiting.isEmpty { waitingList }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(palette.page)
            .navigationTitle("Capture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(isComposing ? "Cancel" : "Done") { dismiss() }.accessibilityIdentifier("capture-cancel")
                }
                if isComposing {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { Task { await send() } } label: {
                            if isSending { ProgressView() } else { Text("Save") }
                        }
                        .accessibilityLabel(isSending ? "Saving" : "Save")
                        .accessibilityIdentifier("capture-save")
                        .disabled(CaptureText.cleaned(text) == nil || isSending)
                    }
                }
                // The keyboard has no way to close it on a phone when the field takes returns.
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focused = false }.accessibilityIdentifier("keyboard-done")
                }
            }
            .onAppear { focused = true }
            .task { await loadWaiting() }
            .task(id: previewKey) { await loadPreview() }
            .sheet(item: Binding(get: { journalDay.map(DayRoute.init) }, set: { journalDay = $0?.day })) { route in
                JournalDayView(day: route.day).environment(\.palette, palette)
            }
        }
        // A swipe down must not throw away what was typed; Cancel is the deliberate way out.
        .interactiveDismissDisabled(isComposing && CaptureText.cleaned(text) != nil)
    }

    private var isComposing: Bool {
        switch sent {
        case .problem, nil: true
        default: false
        }
    }

    // MARK: Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextEditor(text: $text)
                .accessibilityIdentifier("capture-text")
                .accessibilityLabel("Capture text")
                .focused($focused)
                .frame(minHeight: 130)
                .padding(8)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10))
            // Identifiers go on the text itself: on the Label they would be copied onto its icon too.
            Label {
                Text(hint).font(Typo.ui(13)).foregroundStyle(palette.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("capture-hint")
            } icon: {
                Image(systemName: "arrow.turn.down.right").foregroundStyle(palette.tertiary).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Save as").sectionLabel(palette)
                Picker("Save as", selection: $picked) {
                    Text("Auto").tag(HubCaptureKind?.none)
                    ForEach(HubCaptureKind.allCases) { Text($0.title).tag(HubCaptureKind?.some($0)) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("capture-kind")
                if picked == .task {
                    HStack {
                        Text("Due").font(Typo.ui(14)).foregroundStyle(palette.secondary)
                        DueDateButton(due: $due)
                        Spacer()
                    }
                }
            }
            if case .problem(let message)? = sent {
                Text(message).font(Typo.ui(13)).foregroundStyle(palette.danger).accessibilityIdentifier("capture-problem")
            }
        }
        .onChange(of: picked) { _, kind in if kind != .task { due = nil } }
    }

    private var hint: String {
        CaptureHint.text(preview: preview, picked: picked, due: due, today: today, isOffline: isOffline)
    }

    private var previewKey: String { "\(text)|\(picked?.rawValue ?? "")|\(isOffline)" }

    /// Asks Mastisk what it can tell without a model, after the person pauses typing.
    private func loadPreview() async {
        preview = nil
        guard isComposing, let hub = app.hub, let cleaned = CaptureText.cleaned(text), picked == nil || picked == .task, !isOffline else { return }
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        let ts = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: .current).format(Date())
        preview = try? await hub.api.previewCapture(text: cleaned, ts: ts)
    }

    // MARK: After sending

    private func receiptCard(_ receipt: CaptureReceipt) -> some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Label {
                    Text(receipt.headline).font(Typo.ui(17, weight: .semibold)).foregroundStyle(palette.ink)
                        .accessibilityIdentifier("capture-receipt-headline")
                } icon: {
                    Image(systemName: receipt.isUnsure ? "questionmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(receipt.isUnsure ? palette.secondary : palette.positive).accessibilityHidden(true)
                }
                Text(receipt.detail).font(Typo.ui(14)).foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("capture-receipt-detail")
                actions(receipt)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    /// One row when the buttons fit on one line each, else the main actions over "Capture
    /// another": a button label never wraps.
    private func actions(_ receipt: CaptureReceipt) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                receiptButtons(receipt)
                Spacer(minLength: 0)
                captureAnother
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) { receiptButtons(receipt) }
                captureAnother
            }
        }
        .buttonStyle(.bordered)
        .font(Typo.ui(14))
    }

    @ViewBuilder private func receiptButtons(_ receipt: CaptureReceipt) -> some View {
        if let place = receipt.open {
            Button { open(place) } label: { Label("Open", systemImage: "arrow.up.right.square") }
                .fixedSize()
                .accessibilityIdentifier("capture-open")
        }
        if let id = receipt.triageID, !receipt.changeTo.isEmpty {
            Menu {
                ForEach(receipt.changeTo) { kind in
                    Button(kind.title) { Task { await change(id, to: kind) } }
                }
            } label: { Label("Change to…", systemImage: "arrow.triangle.swap") }
                .fixedSize()
                .accessibilityIdentifier("capture-change")
        }
    }

    private var captureAnother: some View {
        Button("Capture another") { reset() }.fixedSize().accessibilityIdentifier("capture-another")
    }

    private func queuedCard(_ queuedText: String) -> some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text("Queued. It will send when connected.").font(Typo.ui(17, weight: .semibold)).foregroundStyle(palette.ink)
                        .accessibilityIdentifier("capture-receipt-headline")
                } icon: { Image(systemName: "clock.fill").foregroundStyle(palette.secondary).accessibilityHidden(true) }
                Text("“\(HubRows.clipped(queuedText, 80))” is saved on this phone. Once Mastisk can be reached it is sent, and you can see here and in Inbox on the To-dos page what it became.")
                    .font(Typo.ui(14)).foregroundStyle(palette.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("capture-receipt-detail")
                HStack {
                    Spacer()
                    Button("Capture another") { reset() }.buttonStyle(.bordered).font(Typo.ui(14)).accessibilityIdentifier("capture-another")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func changedCard(_ kind: HubCaptureKind) -> some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text("Now it is \(kind == .task ? "a to-do" : kind == .note ? "a note" : "a journal line")")
                        .font(Typo.ui(17, weight: .semibold)).foregroundStyle(palette.ink)
                        .accessibilityIdentifier("capture-receipt-headline")
                } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.positive).accessibilityHidden(true) }
                if kind != .note { Text("The first copy stays where it was filed, as plain text.").font(Typo.ui(14)).foregroundStyle(palette.secondary) }
                HStack {
                    Button { open(kind == .task ? .todos : kind == .note ? .notes : .journal(day: today)) } label: { Label("Open", systemImage: "arrow.up.right.square") }
                        .accessibilityIdentifier("capture-open")
                    Spacer()
                    Button("Capture another") { reset() }.accessibilityIdentifier("capture-another")
                }
                .buttonStyle(.bordered).font(Typo.ui(14))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var waitingList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Waiting to send").sectionLabel(palette)
            ForEach(waiting) { row in
                Card(padding: 12) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "clock").foregroundStyle(palette.secondary).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.text).font(Typo.ui(15)).foregroundStyle(palette.ink).lines(2)
                                .accessibilityIdentifier("capture-waiting-row")
                            Text(waitingDetail(row)).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                        }
                        Spacer(minLength: 0)
                        Button("Discard", role: .destructive) { Task { await discard(row) } }
                            .font(Typo.ui(13)).buttonStyle(.borderless)
                            .accessibilityIdentifier("capture-discard")
                    }
                }
            }
        }
    }

    private func waitingDetail(_ row: HubInboxRow) -> String {
        var parts = ["Saved on this phone"]
        if let kind = row.requestedKind { parts.append("as a \(kind.title.lowercased())") } else { parts.append("Mastisk decides when it arrives") }
        if let due = row.requestedDue { parts.append("due \(TodoDay.short(TodoDay.day(of: due), today: today))") }
        return parts.joined(separator: ", ")
    }

    // MARK: Actions

    private func send() async {
        guard let hub = app.hub, let cleaned = CaptureText.cleaned(text) else { return }
        isSending = true
        defer { isSending = false }
        do {
            switch try await hub.capture(cleaned, as: picked, due: picked == .task ? due : nil) {
            case .filed(let result): sent = .filed(CaptureReceipt(result, today: today))
            case .queued: sent = .queued(text: cleaned)
            case .rejected(_, let message): sent = .problem("Mastisk refused it: \(message)")
            }
            if case .problem? = sent {} else { text = ""; due = nil; picked = nil }
            await refresh()
        } catch {
            // The queue could not be written: nothing was saved, so say so and keep the text.
            sent = .problem("Could not save this on the phone: \(error.localizedDescription)")
        }
    }

    private func change(_ itemID: String, to kind: HubCaptureKind) async {
        guard let hub = app.hub, let target = HubTriageTarget(rawValue: kind.rawValue) else { return }
        do {
            switch try await hub.reclassify(itemID: itemID, to: target) {
            case .rejected(_, let message): sent = .problem("Mastisk refused it: \(message)")
            default: sent = .changed(to: kind)
            }
            await refresh()
        } catch {
            sent = .problem(error.localizedDescription)
        }
    }

    private func discard(_ row: HubInboxRow) async {
        guard let id = row.pendingOperationID else { return }
        try? await app.hub?.discard(operationID: id)
        await refresh()
    }

    private func open(_ place: CaptureReceipt.Place) {
        switch place {
        case .journal(let day): journalDay = day
        case .todos: dismiss(); app.show(.todos)
        case .notes: dismiss(); app.show(.notes)
        }
    }

    private func reset() {
        sent = nil
        focused = true
    }

    private func refresh() async {
        await loadWaiting()
        await app.screens?.showCurrent()
        await app.refreshStatus()
    }

    private func loadWaiting() async {
        waiting = await app.hub?.cachedInbox()?.value.filter(\.isPending) ?? []
    }
}

private struct DayRoute: Identifiable {
    let day: String
    var id: String { day }
}

/// One day of the journal, as Mastisk wrote it: the log lines and the day's to-dos.
struct JournalDayView: View {
    let day: String
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var entry: HubJournalDay?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let entry {
                        let log = entry.sections["Log"] ?? entry.bodyMarkdown ?? ""
                        MarkdownView(markdown: log)
                    } else if let problem {
                        Text(problem).font(Typo.ui(14)).foregroundStyle(palette.danger)
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                .padding(20)
            }
            .background(palette.page)
            .navigationTitle(TodoDay.short(day, today: TodoDay.string(Date())))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .task {
                do { entry = try await app.hub?.refreshJournalDay(day).value } catch { problem = HubErrorText.message(for: error) }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
