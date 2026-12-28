# Troubleshooting

Start with `usb-audio-switch doctor`. It shows what is missing and whether the phone is connected.

## The phone is not found

1. Unplug the phone, plug it back in and unlock it.
2. If it asks about USB debugging, tap **Allow**.
3. Turn USB debugging off and on in Settings → Developer options.
4. Try another cable. Many only charge.
5. Run `adb kill-server`, then `adb devices`. This also disconnects other tools that use `adb`.

## The shortcut does nothing

- The phone may not be connected. The app says why a switch was refused: next to the menu bar icon on a Mac, or in a notification on Windows and Linux.
- Another app may use the same keys. Choose a different one under **Shortcut** in the menu.
- On Linux, bind a key to `usb-audio-switch switch` yourself.

## The computer is still audible in Phone mode

On a Mac, allow Audio Switch under System Settings → Privacy & Security → Screen & System Audio Recording, then restart it.

## The phone is too quiet

Use the phone's volume buttons while it is connected. Android keeps a separate volume for this connection.

## Calls

| Problem | What to check |
|---|---|
| "Calls: ready" is missing | It shows only in Phone mode, inside the menu. |
| "Calls: not supported by this phone" | The phone does not allow call audio over USB. Take calls on the phone. |
| No popup | Check that you are in Phone mode. On Linux, install `notify-send`, or use `usb-audio-switch answer`. |
| The caller can't hear you | Allow microphone access, and check which microphone your system uses. |
| The call is on the phone | Choose **Move call here** in the menu, or run `usb-audio-switch call-here`. |

## Computer apps are silent after a crash on Linux

Run `usb-audio-switch` again. It unmutes the apps it had muted.

## Logs

Logs hold status and volume levels, never audio, names or numbers.

- **macOS:** `log stream --predicate 'subsystem == "local.audio-switch"'`
- **Windows:** `%LOCALAPPDATA%\usb-audio-switch\service.log`
- **Linux:** `~/.local/state/usb-audio-switch/service.log`

## Remove everything

1. Run `usb-audio-switch uninstall`, then `npm uninstall -g usb-audio-switch`.
2. To remove the call helper from the phone, run `adb shell rm /data/local/tmp/audio-switch-call.jar`.
3. Turn off USB debugging if you no longer need it.
