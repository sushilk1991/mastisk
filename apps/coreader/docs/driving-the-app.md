# Driving Coreader without a screen

The Debug build can be run off-screen and driven with one-line commands. Nothing appears
on the display and no window takes focus. Build first with `make build`.

```bash
export COREADER_DEV_STATE=$PWD/build/blind     # your own instance and scratch library
scripts/dev_start.sh                            # start (window 1320x860; SIZE=1100x720 to change)
COREADER_MASTISK_LOCAL=http://127.0.0.1:59666 scripts/dev_start.sh   # ... with a Mastisk to talk to
scripts/dev_run.sh --shot /abs/path/shot.png    # capture the window, sheets and popovers
scripts/dev_run.sh --cmd "click 640 400"        # send a command
scripts/dev_run.sh --stop
```

`dev_start.sh` isolates the instance completely: library (`COREADER_LIBRARY`), caches (`COREADER_CACHES`),
Application Support and preferences (`COREADER_SUPPORT`: the hub's outbox, conflict backups, `defaults.plist`),
and the web view's storage all live under `$COREADER_DEV_STATE`. While `COREADER_SUPPORT` is set the app never
looks at the machine's real Mastisk: it probes only the address in `COREADER_MASTISK_LOCAL` (nothing when unset; in the Mastisk library mode the hub uses `COREADER_MASTISK_LIBRARY` instead),
does not use the remembered address or Tailscale, and does not run the `mastisk` command, so "Connect" cannot
repoint a real Mastisk at the scratch library. `~/.local/bin` and agent skill folders are redirected too.
Do not start the Debug binary by hand without these variables: it would share the installed app's preferences.

Coordinates are points from the top-left corner of the window, the same as pixels in a
capture. Wait about a second after a command before capturing; opening a book takes a few.

## Input commands (what a person can do)

| Command | Effect |
| --- | --- |
| `click x y`, `dclick x y`, `rclick x y` | Click, double-click, right-click |
| `move x y` | Move the pointer (hover) |
| `scroll x y dy` | Scroll the view under that point by `dy` points, a little each frame |
| `drag x1 y1 x2 y2` | Press, drag, release |
| `type some text` | Type into the focused text field |
| `key return` | Also `escape`, `tab`, `left`, `right`, `up`, `down`, `delete`, `space` |

## Shortcuts for setting up a state

| Command | Effect |
| --- | --- |
| `import /abs/a.epub\|/abs/b.pdf` | Add files (the file dialog cannot be driven) |
| `link <url, arXiv id or DOI>` | Add a paper or save a web article |
| `findbooks` | Open Find Books. `COREADER_FIND_HOME` is a stand-in home folder for its Downloads and iCloud Drive; `COREADER_OTHER_MACS="Name=ssh-host,…"` stands in for the Macs found over Tailscale |
| `applebooks` | Open Find Books on Apple Books (`COREADER_APPLE_BOOKS` points it at a stand-in folder) |
| `open <part of a title>` / `close` | Open a book / go back to the shelf |
| `next`, `prev`, `goto 0.5` | Turn pages, jump to a fraction of the book |
| `select <text on the visible page>` | Select that text, as dragging over it would |
| `theme paper\|sepia\|dusk\|night` | Switch theme |
| `go <section>` | Show a section of the sidebar by its `AppSection` name: `library`, `notebook`, `graph`, `today`, `ask`, `todos`, `articles`, `notes`, `threads`, `journal`, `openQuestions`, `learning` (Guru), `review`, `projects`, `routines`, `people`, `inventory`, `content`, `suggestions`, `podcasts`, `roundtables`, `mastisk`, `settings` |
| `sidebar on\|off` | Show or hide the sidebar |
| `notebook`, `notebook close`, `notebook book=<title> kind=highlights\|notes\|images color=green sort=book\|newest\|oldest text=<words>` | Open the notebook (all notes), optionally filtered |
| `cover <part of a title>`, `cover all` | Design a new cover (slow: an image model runs) |
| `onboard done` / `onboard reset` | Skip or show the first-run screen |
| `pdfpage /abs/out.png` | Draw the open PDF's current page with PDFKit itself (highlights included) and log its annotations. The window capture does not show PDF highlights; use this |
| `offline on\|off` | Debug build, Mastisk library mode: cut or restore the connection to the library server, keeping the same address and mirror. `COREADER_MASTISK_OFFLINE=1` starts it cut |
| `dump` | Write a line of state to `$COREADER_DEV_STATE/debug.log` |
| `active` | What happens when the window comes to the front: reload the shelf from disk, merge iCloud conflicts (logs `conflicts: checked N books, … merged M`), refresh the hub if it is showing |

### The Mastisk sections

| Command | Effect |
| --- | --- |
| `hub`, `hub today\|articles\|notes\|tasks\|ask\|mastisk` | Today, or that section |
| `hub close` | Back to the shelf |
| `hub note <text>` | Add a plain note |
| `hub capture <text>` | Quick capture: Mastisk decides where it goes (can take ~10 s while its model works) |
| `hub task <text> [due=YYYY-MM-DD] [project=name]` | Add a task. Mastisk refuses a project it does not know (404, shown under "failed") |
| `hub check <part of task text>` | Toggle a task |
| `hub open <part of article title>` | Open an article |
| `hub search <words>` | Search the wiki (Articles section) |
| `hub ask <question>` | Ask (online only; calls Mastisk's model) |
| `hub sync` | Find Mastisk, send queued writes, refresh everything |
| `hub dump` | Log one line: reachable, host and port, counts per section, pending, failed, last sync |
| `hub focus`, `hub first`, `hub checkfirst` | What the Mastisk menu's Focus Input (⌘L), Open First Article (⌥⌘O) and Check Off First Open Task (⌥⌘↩) do |

The hub's cache is `$COREADER_DEV_STATE/caches/Hub/<server>/`, its outbox
`$COREADER_DEV_STATE/support/Hub/<server>/outbox.json`. To test offline, stop the Mastisk
(or point `COREADER_MASTISK_LOCAL` at a dead port) and use the same commands: rows made then show as waiting,
and survive restarting the app. `hub.json` (the address the phone reads) is written into the scratch library
only when Mastisk's health advertises a `public_url`; a loopback address is never shared.

### Accessibility and menus

| Command | Does |
| --- | --- |
| `ax` | Log the accessibility tree of the front window (and any sheet): role, label, value, help, `disabled`, `selected`, `FOCUSED`, and `UNLABELED` on a button, field or toggle with no name. Ends with a count and whether macOS full keyboard access is on. Page text inside the book or the Mastisk web tab belongs to WebKit and is not listed |
| `menu` | Log the main menu with its shortcuts |
| `menu press <title>`, `menu key cmd+shift+h` | Choose a menu item by title, or send a key combination to the menu. An unattended app is never frontmost, so SwiftUI has not refreshed which items are enabled: gated items (Mastisk menu on other sections) report "shown disabled" and may not run. Test those through the commands above |

The Go and Mastisk menus are the keyboard map: ⌘1 to ⌘9 are the first nine sections in the sidebar's order,
⌃⌘S shows or hides the sidebar, ⇧⌘H is Today, ⌘L focuses the section's input, ⌥⌘O opens the first article,
⌥⌘↩ checks off the first open task, ⌘R syncs.
Other buttons are reachable with Tab only when macOS full keyboard access is on (System Settings, Keyboard).

## On-screen, on test data

`scripts/dev_visible.sh` starts a built Debug app in front of you, on test data. It refuses unless
`COREADER_LIBRARY`, `COREADER_CACHES` and `COREADER_SUPPORT` are set, exist and are outside `~/Library`
(symlinks resolved), and unless `COREADER_MASTISK_LOCAL`, when given, is a loopback address.

```bash
mkdir -p ~/coreader-test/{library,caches,support}
COREADER_LIBRARY=~/coreader-test/library COREADER_CACHES=~/coreader-test/caches COREADER_SUPPORT=~/coreader-test/support \
COREADER_MASTISK_LOCAL=http://127.0.0.1:59666 scripts/dev_visible.sh [path/to/Coreader.app]
```

It runs a temporary copy of the app with bundle id `com.sushil.coreader.test`, no `coreader://` or file-type
claims, re-signed ad hoc, started as a plain process (not through `open`), and unregisters and deletes the copy
when the app quits. The window shows a TEST DATA tag and the Dock icon a TEST badge; updates are off. A
`.app` built on another machine works as is (the script clears quarantine and re-signs the copy). For scripted
checks add `COREADER_OFFSCREEN=1 COREADER_DEBUG_LOG=<file> COREADER_COMMANDS=<file>` and run it in the background.

Sample files: `build/samples/alice.epub`, `build/samples/alice.azw3`, `build/samples/attention.pdf`.
The scratch library is `$COREADER_DEV_STATE/library` (plain folders and Markdown you can inspect).

Limits: the capture is drawn by the app itself, so PDF highlights (see `pdfpage`), text selection tint inside a PDF and
window shadows are not shown, and a small smudge can appear where a floating bar overlaps
book text. The system file dialog and native menus cannot be captured or driven: use the
shortcuts above and press `key escape` if one opens.

Scroll cost: `bench x y dy` scrolls down `dy` points and back in 40-point steps, finishing each step
before the next, and logs `bench steps=… total=… p95=… max=… over16=…` (milliseconds per step). Use this
to compare two builds; it is steady where wall-clock stutter counts are not.

Stutter: start with `COREADER_HITCHES=1` (`scripts/dev_start.sh COREADER_HITCHES=1`) and every stretch
where the main thread was blocked for more than 20 ms is written to `debug.log` as `hitch N ms`.
