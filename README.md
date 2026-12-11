# Burrow

A small, fast, native file manager for macOS. It fixes the parts of Finder that don't make sense:
Return opens, cut and paste work, the path is always visible and typeable, folders stay on top,
and every file change can be undone.

![icon](Resources/AppIcon-1024.png)

## Use it

| Key | Does |
| --- | --- |
| Return | Open |
| F2 | Rename (selects the name, not the extension) |
| Space | Quick Look |
| Backspace or Left | Up a folder |
| Right | Into the selected folder |
| Cmd+[ and Cmd+] | Back and forward |
| Cmd+L, or type `/` or `~` | Type a path. Tab completes folder names |
| Cmd+F | Filter this folder. Esc clears |
| Cmd+C, Cmd+X, Cmd+V | Copy, cut, paste files (works with Finder too) |
| Cmd+Opt+C | Copy the path |
| Cmd+Z | Undo any rename, move, copy or trash |
| Cmd+Backspace or Fn+Delete | Move to Trash |
| Cmd+Shift+N, Cmd+Opt+N | New folder, new file |
| Cmd+Shift+. | Show hidden files |
| Cmd+T, Cmd+1 to Cmd+9 | New tab, jump to a sidebar favorite |
| Cmd+Opt+T | Open Terminal here |

- Drag files in and out like Finder: same disk moves, another disk copies. Option copies, Command moves.
- Drag a folder into the sidebar to pin it. Right-click a favorite to remove it.
- The status bar adds up the size of selected folders.
- The list refreshes by itself when files change.

## Make it the default

**Burrow > Make Burrow the Default File Viewer** sends "Show in Finder" (from most apps) and
folder opens to Burrow. The same menu item switches back to Finder.

Finder still owns the desktop, the Trash, and every app's Open/Save window. macOS doesn't let
another app take those over.

## Build

Needs only the Xcode Command Line Tools.

```
scripts/build.sh            # build/Burrow.app
scripts/build.sh --install  # also replaces /Applications/Burrow.app
.build/debug/Burrow --selftest   # file-operation checks (after `swift build`)
```

The app is ad-hoc signed, so macOS may ask again for Desktop/Documents/Downloads access after a rebuild.

Open Terminal Here uses Terminal.app. For another terminal:
`defaults write com.dmidye.burrow terminalBundleID com.googlecode.iterm2`
