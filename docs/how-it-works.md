# How it works

One part runs on the computer and owns the switch. For Android, two small helpers run on the phone through `adb`: `scrcpy` for music and `CallBridge` for calls.

```
 PHONE                         USB-C                    COMPUTER
 music and app sound  --> scrcpy ------------------>  phone side --+
 caller's voice       --> CallBridge -------------->  phone side --+--> headset
 your voice           <-- CallBridge <--------------  microphone   |
                                      browser, meetings, players --+
                                                    computer side
```

Only one side is audible at a time. The other is muted.

## Switching

1. The headset volume fades to zero.
2. The side you are leaving is muted. If that fails, the switch stops and you stay where you were.
3. Its music is paused. This is always a pause, never a toggle, so it cannot start playback.
4. The volume fades back to where it was.

New apps are muted as they appear. Audio you muted yourself is left alone.

| | Muting | Pausing computer music |
|---|---|---|
| macOS | Core Audio process taps | The system's Now Playing control (a private macOS function) |
| Windows | Each app's volume mixer session | System media controls |
| Linux | Each PulseAudio or PipeWire stream | `playerctl` |

## Phone calls

Android has a system feature that hands call audio to a trusted program, and `adb` is allowed to use it on phones that support it. `CallBridge` uses it to send the caller's voice to the computer and play your voice into the call, as 16 kHz mono audio.

1. In Phone mode, the helper reports when the phone rings.
2. While it rings, a second copy loads and waits, so the audio is ready when the call connects.
3. **Allow** presses the phone's answer key. **Reject** presses its hang-up key.
4. The phone's own speaker and microphone are disconnected from the call. Android reconnects them if the app closes or the cable comes out.
5. Quiet callers are boosted up to 5 times, and loud ones are limited so they don't distort.
6. After the call, Android may resume the music. The app waits up to about 3 seconds for that and pauses it once.

### Why not Bluetooth?

A Mac can connect to a phone as a hands-free device, but macOS 26 on Apple silicon refused to open the call audio channel (`kIOReturnUnsupported`). Other developers report the same error.

## Staying quiet when something breaks

- **The cable comes out or the app dies:** a small command waiting on the phone sees the link close and pauses playback.
- **The phone's audio stream stops:** the phone is paused and the stream restarts.
- **The app crashes on Linux:** the apps it muted are on record, and are unmuted at the next start.

## iPhone

macOS can capture a wired iPhone's screen and sound, the way QuickTime Player does. The app plays the sound only. iOS offers no way to pause its music from the computer, so it is muted instead. Windows and Linux have no built-in equivalent.

## Where things are

| Path | What it is |
|---|---|
| `Sources/` | The Mac app, in Swift. The switching and call rules are in `StayWiredCore`. |
| `lib/` | The Windows and Linux service, in Node.js, with one audio adapter per system in `lib/platform/` |
| `android/` | The phone-side call helper |
| `bin/cli.js` | The command line |
| `test/`, `Tests/` | Tests for Node.js and Swift. `test/linux/` is the Docker check. |

The switching and call rules exist twice, in Swift and in JavaScript. Change both together.
