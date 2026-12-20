import CoreaderKit
import CoreaderUI
import SwiftUI

/// A date for a to-do: today, tomorrow, next Monday, any day, or none. `due` is `YYYY-MM-DD`.
struct DueDateButton: View {
    @Binding var due: String?
    var placeholder = "No date"
    @Environment(\.palette) private var palette
    @State private var choosing = false

    private var today: String { TodoDay.string(Date()) }

    var body: some View {
        Menu {
            Button { due = today } label: { Label("Today", systemImage: "sun.max") }
            Button { due = TodoDay.adding(1, to: today) } label: { Label("Tomorrow", systemImage: "sunrise") }
            Button { due = nextMonday() } label: { Label("Next Monday", systemImage: "calendar.badge.clock") }
            Button { choosing = true } label: { Label("Choose a date…", systemImage: "calendar") }
            if due != nil { Button(role: .destructive) { due = nil } label: { Label("No date", systemImage: "xmark.circle") } }
        } label: {
            Chip(due.map { TodoDay.title(TodoDay.day(of: $0), today: today) } ?? placeholder, symbol: "calendar", isSelected: due != nil)
                .tapTarget()
        }
        .accessibilityLabel("Date")
        .accessibilityValue(due.map { TodoDay.title(TodoDay.day(of: $0), today: today) } ?? "None")
        .accessibilityIdentifier("due-date-button")
        .sheet(isPresented: $choosing) { DayPicker(due: $due).environment(\.palette, palette) }
    }

    private func nextMonday() -> String {
        let weekday = Calendar.current.component(.weekday, from: Date())
        let ahead = (9 - weekday) % 7
        return TodoDay.adding(ahead == 0 ? 7 : ahead, to: today)
    }
}

private struct DayPicker: View {
    @Binding var due: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            DatePicker("Date", selection: $date, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding()
                .accessibilityIdentifier("day-picker")
            Spacer()
                .navigationTitle("Choose a date")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { due = TodoDay.string(date); dismiss() }.accessibilityIdentifier("day-picker-done")
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .background(palette.page)
        .onAppear { if let due, let existing = TodoDay.date(due) { date = existing } }
    }
}
