# MoveMailToFolder

Background macOS app: `Ctrl-Cmd-M` in Apple Mail opens a keyboard-only folder picker and moves
the selected messages. See `README.md` for usage.

## Layout

- `MoveMailToFolder.swift`: the whole app, kept in one file on purpose (logic, Mail access,
  hot key, picker, app delegate, icon drawing, `main`).
- `build.sh`: compile with `swiftc`, stamp `VERSION` into `Info.plist`, generate the icon,
  ad-hoc sign, run the self-test. `install` / `uninstall` handle `~/Applications` and the
  LaunchAgent `local.movemailtofolder`. `release` zips the app and publishes GitHub release
  `v<VERSION>` with `gh`; it refuses unless the tree is clean and equal to `origin/main`.
- `docs/superpowers/`: design and plan the app was built from (local only, git-ignored).

No Xcode project, no packages, no third-party dependencies.

## Commands

- `./build.sh`: build and run the self-test (must print `selftest ok`).
- `build/MoveMailToFolder.app/Contents/MacOS/MoveMailToFolder --list`: print every folder
  Mail reports. Read-only, but it outputs the user's private folder names, so pipe it to
  `wc -l` or similar instead of reading it.
- Relaunch after a build: `pkill -x MoveMailToFolder; open build/MoveMailToFolder.app`.

## Things that are not obvious

- Mail's AppleScript `name of mailbox` is only the leaf name, yet addressing a nested mailbox
  needs the full path (`mailbox "Parent/Child" of account "X"`). `fetchMailboxes()` therefore
  reads the path from the object specifier (`keyAEKeyData`). `every mailbox of account` is a
  flat list that already contains nested mailboxes.
- The app has no main menu (`LSUIElement`), so `Cmd-A/C/V/X/Z` are routed by hand in
  `PickerPanel.performKeyEquivalent`.
- The picker is a non-activating panel: Mail stays the active app, which is what returns focus
  to Mail and keeps the hot key registered (it is registered only while Mail is frontmost).
- `NSAppleScript` runs on the main thread; the folder fetch blocks it briefly at each opening.
- Ad-hoc signing changes the code identity on every build, so macOS re-asks for the Automation
  permission; the consent dialog closes the picker.
- Started with `--login` (LaunchAgent) the app stays silent; started by hand it shows the
  settings window.

## Rules

- Pure logic changes need a matching `precondition` in `runSelfTest()`.
- Never move the user's real mail to test. Hot key, picker and moving are verified by the user
  by hand; say clearly what was not verified.
- Do not run `./build.sh install` or `./build.sh release` without being asked.
- Bump `VERSION` only when asked.
