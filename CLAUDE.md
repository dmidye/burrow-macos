# Burrow - notes for Claude sessions

Native AppKit file manager (Swift 5 mode, SwiftPM, no dependencies, no Xcode project).
Built with the Command Line Tools only: `xcodebuild` does not exist on this Mac, and XCTest isn't
available, so tests live in `--selftest`.

## Build, test, deploy

- `swift build` then `.build/debug/Burrow --selftest` - must print ALL PASSED. Add a check there
  for any change to FileOps, DirectoryLoader, sorting or DropRules.
- Deploy = `scripts/build.sh --install` (quits the running copy, replaces /Applications/Burrow.app).
- Look at the UI without screen-recording rights: run the binary directly with
  `--folder <dir> [--select name] [--filter text] [--rename name] --snapshot out.png`
  (see DevHooks.swift). Wrap it in `perl -e 'alarm 20; exec @ARGV' ...` (there is no `timeout`).
  Running the binary directly inherits the terminal's folder access, so no permission prompts.
  The snapshot can't draw the tab bar or window blur.

## Layout

- `FileOps.swift` - every file change (plan -> resolve clashes -> execute), one shared UndoManager,
  Busy (status bar jobs), Clipboard (cut = remember pasteboard changeCount).
- `FileListController*.swift` - table, keys, rename editing, context menu, drag/drop, Quick Look.
- `BrowserWindowController.swift` - window/tab, toolbar (path field with Tab completion, filter), history.
- `SidebarController.swift` - favorites (UserDefaults) and mounted volumes.
- `AppDelegate.swift` - main menu, windows/tabs, open/reveal events, default-file-viewer toggle.

## Decisions (don't regress)

- Return opens, F2 renames, Backspace/Left goes up. Folders always sort first.
- Replace and undo never delete: they move items to the Trash.
- Sidebar drags are link-only, so dragging a favorite can never move the real folder.
- With NSFileViewer set to Burrow, "Show in Finder" arrives as an ordinary open-documents event
  (verified 2026-09-27 with a per-process `-NSFileViewer com.dmidye.burrow`), handled by
  `application(_:open:)`. The 'misc'/'mvis' handler is only for scripts that send Finder's reveal event.
- Never flip the global NSFileViewer / folder handler during testing; that is the user's call
  via the menu item.
