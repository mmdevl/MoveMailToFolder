# MoveMailToFolder

Move the selected message(s) in Apple Mail to any folder using only the keyboard,
like Outlook's *Message > Move > Choose Folder…*.

1. Select one or more messages in Mail.
2. Press `Ctrl-Cmd-M`.
3. Type part of the folder name (any words of the full path, any order). With an empty
   search, the last 10 folders you used are listed.
4. `↑`/`↓` to choose, `Enter` to move, `Esc` to cancel.

## Install

### Download

Get `MoveMailToFolder-vX.Y.Z.zip` from the
[latest release](https://github.com/mmdevl/MoveMailToFolder/releases/latest), unzip it and move
the app to `Applications`. The app is not notarized, so macOS blocks the first start; clear
the download flag once:

```sh
xattr -dr com.apple.quarantine /Applications/MoveMailToFolder.app
```

The download is built for Apple silicon and does not start at login by itself (add it under
System Settings → General → Login Items, or build from source).

### Build from source

Requires macOS with the Swift compiler (Xcode or the Command Line Tools).

```sh
./build.sh install     # build, copy to ~/Applications, start at login
./build.sh uninstall   # remove the app and its login entry
./build.sh             # build only, into build/MoveMailToFolder.app
```

On first use macOS asks whether MoveMailToFolder may control Mail. Allow it, then press the
shortcut again. The app is signed ad hoc, so macOS asks again after every rebuild.

## Menu bar icon

The icon's menu offers *Hide from menu bar* and *Quit*. To get a hidden icon back, open the
app again (Finder or Spotlight): a small window with the same option appears.

## Changing the shortcut

Edit `hotKeyCode`, `hotKeyModifiers` and `hotKeyLabel` at the top of `MoveMailToFolder.swift`
and rebuild. The shortcut is only active while Mail is the frontmost app.

## How it works

A small background app drives Mail through its AppleScript interface. Mail extensions
(MailKit) cannot add commands or move selected messages, which is why this is not an extension.
The version number lives in `VERSION`.

## Releasing

Bump `VERSION`, commit, push to `main`, then `./build.sh release` (needs the `gh` CLI). It
builds the app, zips it and publishes GitHub release `v<VERSION>` with the zip attached.
