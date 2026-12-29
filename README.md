# StayWired

**One wired earphone for your phone and computer.** No pairing, no charging, no Bluetooth. Stay wired.

Plug your earphones into the computer and your phone into its USB-C port. Two keys switch between them, for music and for phone calls.

![Animation: a switch inside the computer lets either the phone or the computer reach your wired earphones. One key flips it, and phone calls use the same cable.](https://cdn.jsdelivr.net/npm/staywired/docs/how-it-works.svg)

<!-- drawing -->
```
  PHONE              USB-C cable   COMPUTER                          EARPHONES
  ┌──────────────┐                ┌─────────────────────────────┐
  │              │                │                             │      (|    |)
  │ ▂▅▇▃▆▂▅      │──♪───♪───♪───♪───♪───♪───♪───♪o              │       │    │
  │ music        │                │               \  SWITCH     │       └─┬──┘
  │              │                │                o♪───♪───♪───♪───♪───♪─┘
  │              │                │ ▂▅▇▃▆▂▅ MUTED               │
  │              │                │ ─────────────o              │
  │              │                │ browser, meetings           │
  │              │                │                             │
  └──────────────┘                └─────────────────────────────┘
```
<!-- /drawing -->

| Mode | What you hear | Phone calls |
|---|---|---|
| **Phone** | The phone's music. The computer is silent. | A popup asks **Allow** or **Reject** |
| **Mac** or **Computer** | The computer only. The phone's music is paused. | Stay on the phone |

When you switch, music on the other device is paused and everything else on it is muted, including videos, meetings and apps you open later. The new device then fades in, so nothing is suddenly loud.

## Start

```
npm install -g staywired
staywired
```

It checks your setup and tells you what to install if something is missing. To watch the animation in a terminal, run `staywired demo`.

| System | How to switch |
|---|---|
| macOS | **⌥S** (Option + S), or **Switch to Phone / Mac** in the menu bar |
| Windows | **Alt+Q**, or **Switch to Phone / Computer** in the tray icon's menu |
| Linux | Bind any keys to `staywired switch` in your desktop's keyboard settings |

On macOS and Windows you can choose another key under **Shortcut** in the menu.

## What works where

| | Android 11+ music | Android calls | iPhone music |
|---|---|---|---|
| macOS 14.4+ | Yes | Yes | Yes, muted but not paused |
| Windows 10/11 | Yes | Yes | No |
| Linux (PulseAudio or PipeWire) | Yes | Yes | No |

**How far each has been tested**

- **macOS with a Pixel 10:** music, switching and a real phone call.
- **Linux:** automated checks on a real sound server, with a simulated phone.
- **Windows:** the code compiles, but it has not run on a real PC yet.
- **iPhone:** not tried with a real iPhone yet.

## What you need

- Wired earphones plugged into the computer, with a microphone if you want to take calls. Other headphones work too.
- A USB-C cable that carries data
- Node.js 20 or later

**For an Android phone**

1. Install `scrcpy` 3.0 or later, and `adb`:
   - macOS: `brew install scrcpy` and `brew install --cask android-platform-tools`
   - Windows: `winget install --exact Genymobile.scrcpy`, which includes `adb`
   - Linux: `adb` from your package manager, and [scrcpy for Linux](https://github.com/Genymobile/scrcpy/blob/master/doc/linux.md). Some distributions package a version that is too old.
2. On Linux, also install `playerctl`, `pactl` (`pulseaudio-utils`) and `notify-send` (`libnotify-bin`).
3. On the phone, turn on USB debugging in Settings → Developer options.
4. Plug it in, unlock it and approve the computer.

**For an iPhone (Mac only)**

1. Plug it in, unlock it and tap **Trust**.
2. Choose **Use an iPhone** in the menu bar.
3. Allow Camera and Microphone access. macOS treats a wired iPhone as a camera; the app plays its audio and never uses the video.

## Phone calls (Android)

Calls work in Phone mode. The menu shows **Calls: ready** when they are available.

- **Allow** answers the call, pauses the phone's music, and uses the computer's headset and microphone. The music stays paused afterwards.
- **Reject** declines the call.
- **If you answer on the phone instead,** the call still moves to your earphones and the popup changes to the call controls.
- **A call you are already on** moves to the headset when you switch to Phone, and goes back to the phone when you switch away. While it is on the headset, the phone's own speaker and microphone are silent.
- **During a call,** the popup stays up with **End call** and **Move to phone**.

Allow microphone access if your system asks. Calls use the USB cable, unless you choose the experimental Bluetooth connection. Not every phone allows this; the menu says so if yours does not. WhatsApp and similar app calls have not been tested.

On Linux the popup is a desktop notification. If yours has no buttons, bind keys to `staywired answer` and `staywired reject`.

iPhone calls are not handled here. Macs already support them: turn on **Calls on Other Devices** in the iPhone's Phone settings.

## Bluetooth instead of the cable (experimental, Mac with Android)

Your earphones stay wired; only the link between the phone and the Mac changes. The cable stays the default.

1. Pair the phone with the Mac over Bluetooth, and plug in the cable once.
2. Choose **Connection → Bluetooth** in the menu bar and allow Bluetooth access.
3. When the menu says **Phone connected over Bluetooth**, unplug the cable.

- **After the phone restarts,** plug in the cable once more. This starts a small helper on the phone, which keeps running until the next restart.
- **Expect a delay** of about half a second to a second for music.
- **Out of range,** the phone pauses its music after about 4 seconds.
- **Security:** only a Mac that has the key set up over the cable can connect. Sound and commands are encrypted with new keys for every connection, on top of Bluetooth's own encryption. This has not had an independent security review.
- **To stop the phone helper,** restart the phone.

## Commands

| Command | What it does |
|---|---|
| `staywired` | Starts it. On a Mac, it first installs the app in `~/Applications`. |
| `staywired switch` | Switches between phone and computer |
| `staywired stop` | Quits |
| `staywired doctor` | Checks what is installed and connected |
| `staywired demo` | Shows how it works |
| `staywired uninstall` | Removes the app and its settings |

These work on Windows and Linux. On a Mac, use the popup and the menu bar.

| Command | What it does |
|---|---|
| `staywired answer` | Answers a ringing call here |
| `staywired reject` | Rejects a ringing call, or ends the current one |
| `staywired call-phone` | Moves the call to the phone |
| `staywired call-here` | Moves the call back to the computer |

## Good to know

- **Meetings:** switching to Phone mutes what you hear, but your microphone stays live in the meeting. You get a warning first.
- **If the cable comes out,** an Android phone is paused so it doesn't play aloud. An iPhone can't be paused this way.
- **If the app crashes** while you are on Phone, computer audio on a Mac or Windows becomes audible again. On Linux it stays muted until you start the app again.
- **Protected apps** may block audio capture.

If something doesn't work, see [Troubleshooting](docs/troubleshooting.md).

## Security

- Phone audio, including calls, stays on the cable unless you choose Bluetooth. Wireless `adb` devices are ignored.
- Nothing is recorded. Logs hold call status and volume levels, never audio, names or numbers.
- On a Mac, system audio access is needed only to mute other apps.
- No app is installed on an Android phone. Small helper files run from its temporary folder while connected. The Bluetooth one keeps running until the phone restarts.
- USB debugging gives an approved computer broad control of your phone. Approve only computers you trust, and turn it off when you don't need it.

## Licence

[MIT](LICENSE)

## Development

| Command | What it does |
|---|---|
| `./build.sh` | Builds the Mac app (needs Xcode) |
| `npm test` | Runs the unit tests |
| `npm run test:linux` | Runs the Linux version against a real sound server in Docker |
| `npm run build:call-bridge` | Rebuilds the phone-side call helper (needs a JDK and the Android SDK) |
| `npm run animation` | Rebuilds the animation |

See [How it works](docs/how-it-works.md) for the design, and the [changelog](CHANGELOG.md) for what changed.
