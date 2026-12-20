#if DEBUG
import Foundation
import Testing
@testable import CoreaderKit

@Suite struct CompanionDebugLaunchTests {
    @Test func routes() {
        let cases: [(String, DebugRoute)] = [
            ("library", .library), ("notebook", .notebook), ("settings", .settings),
            ("hub.today", .hubToday), ("hub.articles", .hubArticles), ("hub.notes", .hubNotes), ("hub.tasks", .hubTasks),
            ("hub.ask", .hubAsk), ("hub.capture", .hubCapture), ("hub.sync", .hubSync),
            ("graph", .graph(books: false, focus: nil)), ("graph.books", .graph(books: true, focus: nil)),
            ("graph.focus:agent-skills", .graph(books: false, focus: "agent-skills")), ("insights", .insights),
            ("book:Dune", .book("Dune")), (" book: The Dune ", .book("The Dune")),
            ("hub.article:skill comp", .hubArticle("skill comp")),
            ("read:Dune", .read("Dune", fraction: nil)),
            ("read:Dune@0.4", .read("Dune", fraction: 0.4)),
            ("read:Dune@7", .read("Dune", fraction: 1)),
            ("read:Dune@-1", .read("Dune", fraction: 0)),
            ("read:Me@Work", .read("Me@Work", fraction: nil)),
            ("read:Me@Work@0.5", .read("Me@Work", fraction: 0.5)),
        ]
        for (text, expected) in cases { #expect(DebugLaunch.parseRoute(text) == expected, "\(text)") }
        for bad in ["", "  ", "nope", "book:", "read:", "read:@0.5", "hub.article:", "hub.", "Library"] {
            #expect(DebugLaunch.parseRoute(bad) == nil, "\(bad)")
        }
        #expect(DebugLaunch.parseRoute(nil) == nil)
        #expect(DebugRoute.hubArticle("x").needsHubData && !DebugRoute.hubToday.needsHubData && !DebugRoute.read("x", fraction: nil).needsHubData)
    }

    @Test func actions() {
        let text = "note:buy milk; capture:call Ana tomorrow;task:Send invoice; check:invoice;uncheck: invoice ;booknote:Dune|a thought | with a bar;ask:Dune|a line | with a bar;ask:Dune;status:Dune=reading;status:Dune=to-read;status:Dune=read;sync"
        #expect(DebugLaunch.parseActions(text) == [
            .note("buy milk"), .capture("call Ana tomorrow"), .task("Send invoice"), .check("invoice"), .uncheck("invoice"),
            .bookNote(title: "Dune", text: "a thought | with a bar"),
            .ask(title: "Dune", selection: "a line | with a bar"),
            .ask(title: "Dune", selection: nil),
            .status(title: "Dune", .reading), .status(title: "Dune", .toRead), .status(title: "Dune", .read), .sync,
        ])
    }

    @Test func badActionsAreReportedNotDropped() {
        let parsed = DebugLaunch.parseActions("note:;frobnicate:x;status:Dune=finished;booknote:Dune;booknote:|x;status:=read;nocolon")
        #expect(parsed == [.invalid("note:"), .invalid("frobnicate:x"), .invalid("status:Dune=finished"), .invalid("booknote:Dune"),
                           .invalid("booknote:|x"), .invalid("status:=read"), .invalid("nocolon")])
        #expect(parsed[0].label == "invalid(note:)")
        #expect(DebugLaunch.parseActions(nil).isEmpty && DebugLaunch.parseActions(" ; ;").isEmpty)
    }

    @Test func mastiskOverrideAllowsPlainHTTPOnlyOnLoopback() {
        #expect(DebugLaunch.mastiskOverride("http://127.0.0.1:5555") == URL(string: "http://127.0.0.1:5555"))
        #expect(DebugLaunch.mastiskOverride(" http://localhost:8080/ ") == URL(string: "http://localhost:8080"))
        #expect(DebugLaunch.mastiskOverride("HTTP://LOCALHOST:8080/api?x=1") == URL(string: "http://localhost:8080/api"))
        #expect(DebugLaunch.mastiskOverride("https://mini.example.ts.net:8443") == URL(string: "https://mini.example.ts.net:8443"))
        #expect(DebugLaunch.mastiskOverride("mini.example.ts.net") == URL(string: "https://mini.example.ts.net"))
        for refused in ["http://mini.example.ts.net:5555", "http://192.168.1.5:5555", "http://0.0.0.0:5555", "http://127.0.0.1.evil.com", "http://u:p@127.0.0.1:1",
                        "https://localhost:5555", "ftp://127.0.0.1", "", "  "] {
            #expect(DebugLaunch.mastiskOverride(refused) == nil, "\(refused)")
        }
        #expect(DebugLaunch.mastiskOverride(nil) == nil)
    }

    @Test func titleMatchingIgnoresCaseAndAccents() {
        let titles = ["Dune", "Émile, ou De l'éducation", "Emma"]
        #expect(DebugLaunch.firstMatch("emile", in: titles, by: { $0 }) == "Émile, ou De l'éducation")
        #expect(DebugLaunch.firstMatch("EM", in: titles, by: { $0 }) == "Émile, ou De l'éducation")
        #expect(DebugLaunch.firstMatch("zzz", in: titles, by: { $0 }) == nil && DebugLaunch.firstMatch(" ", in: titles, by: { $0 }) == nil)
    }

    @Test func theStateLineIsOneLine() {
        var state = DebugState()
        #expect(state.line() == "library=unknown books=- annotations=- hubReachable=unknown host=- digestThreads=- articles=- notes=- tasks=- pending=- failed=- route=none actions=-")
        state.library = "ready"; state.books = 3; state.annotations = 5; state.hubReachable = true; state.host = "127.0.0.1"
        state.digestThreads = 1; state.articles = 2; state.notes = 3; state.tasks = 4; state.pending = 0; state.failed = 1; state.route = "ok"
        state.actions = ["note:done", "capture:queued", "task:error: bad\nthing"]
        let line = state.line()
        #expect(!line.contains("\n"))
        #expect(line == "library=ready books=3 annotations=5 hubReachable=true host=127.0.0.1 digestThreads=1 articles=2 notes=3 tasks=4 pending=0 failed=1 route=ok actions=note:done | capture:queued | task:error: bad thing")
    }
}
#endif
