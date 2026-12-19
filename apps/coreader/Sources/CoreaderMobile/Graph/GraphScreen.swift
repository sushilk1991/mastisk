import CoreaderUI
import SwiftUI

/// Placeholder until the Graph slice replaces it: `SectionRouter`'s `.graph` case points here.
struct GraphScreen: View {
    @Environment(\.palette) private var palette

    var body: some View {
        EmptyState(symbol: AppSection.graph.symbol, title: "Graph",
                   message: "How your books, notes and ideas connect will show up here.")
            .background(palette.page)
            .navigationTitle("Graph")
            .navigationBarTitleDisplayMode(.inline)
    }
}
