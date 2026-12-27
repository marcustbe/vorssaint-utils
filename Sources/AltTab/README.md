# AltTab, embedded

A port of [AltTab](https://github.com/lwouis/alt-tab-macos) by Louis Pontoise
(GPL-3.0), taken at upstream commit `950c1a4` (2026-11-17, app version 11.9.2),
built into Vorssaint as the opt-in `altTab` tool. ShortcutRecorder
(`Sources/ShortcutRecorder`, see its `UPSTREAM`) and `ObjCExceptionCatcher`
(`Sources/AltTabObjC`) come from the same repository. Resources live in
`Resources/AltTab` and `Resources/ShortcutRecorder`; `build.sh` copies them
into `AltTab.bundle` and `ShortcutRecorder_ShortcutRecorder.bundle`.

`build.sh` compiles this folder as its own Swift 5 module (`AltTab`), rebuilt
only when a file here changes. Vorssaint talks to it through `AltTabHost`
(`Embedded/EmbeddedHost.swift`) from `Services/AltTab/AltTabService.swift`.

## What changed from upstream

- Runs inside the host process: `App` is no longer the `NSApplication`
  (`App.shared` is `NSApp`), starts from `AltTabHost.start()`, and can be
  suspended (shortcuts off, ⌘⇥ back to macOS) instead of quitting. Its own
  menu bar item, main menu, Quit buttons, login item and "move to
  Applications" prompt are off; a login-item migration that would have removed
  the host's login item is disabled.
- Settings live in `<host bundle id>.alttab`, never in the host's defaults. The
  first start copies the AltTab app's settings (`com.lwouis.alt-tab-macos`)
  and picks Stage Manager order for every shortcut.
- New window order "Stage Manager Order" (`switcher/state/StageManagerOrder.swift`):
  the stage first, then the recent apps strip from top to bottom, display by
  display starting with the one in use.
- No Sparkle, AppCenter, feedback window, license server or trial: every
  feature is unlocked. The About page still links to AltTab's support page.
- Strings, images and the SF Pro Text subset load from `AltTab.bundle`
  (`NSLocalizedString` is shadowed in `Embedded/EmbeddedHost.swift`).
- AltTab's Carbon hotkey handlers only answer AltTab's own hotkey signature,
  so the host's hotkeys on the same event target keep working.
- ShortcutRecorder reads its style data sets as plain JSON files when no asset
  catalog is present.
