# Faders

A menu bar mixer for macOS 14.4 and later: a volume slider and mute for each app, boost up to 150%, an output switcher, a separate output for any app, and microphone control. It can stand in for the Sound menu: it lists the output devices with AirPods battery and links to the rest. No driver to install.

<img src="screenshot.png" width="280" alt="The Faders menu: main volume, microphone, and a slider made of live bars for each app, with one equalizer open">

- **Mute.** Click an app's icon to mute it, and again to bring it back.
- **Levels per device.** Each app's level is remembered separately for every output. On a device where you have not set an app yet, it starts from the last level you chose.
- **Shortcuts.** ⌃⌥⌘↑ and ⌃⌥⌘↓ change the app in front by 5%, and ⌃⌥⌘M mutes it. Turn them off in the settings.
- **Equalizer.** The small faders next to an app open five bands and a few presets. It is saved for each app and output, like the level.
- **Looks.** The gear opens the settings: color, live or plain sliders, compact or wide window, menu bar icon, and whether to show the microphone.
- **Live sliders.** Each app's slider is drawn from its sound: low notes on the left, high on the right. Bars up to the handle are coloured, and orange past 100%. They move only while the menu is open.

## Build and run

Needs only the Xcode Command Line Tools.

```bash
./scripts/build-app.sh install
```

This builds `build/Faders.app`, copies it to `/Applications` and opens it. Without `install` it only builds. macOS asks once for system audio access, because reading an app's sound is the only way to change its volume.

## How it works

- An app at 100% with a flat equalizer is left alone.
- For any other level, Faders mutes the app with a Core Audio process tap and plays the captured sound back at the new level through the same output.
- While the menu is open, apps at 100% get a listen-only tap for their moving bars. Their sound is not touched.
- Taps belong to the Faders process, so quitting it gives every app its own volume back.

| Path | What it holds |
| --- | --- |
| `Sources/RenderCore` | The audio callback, in C so it never locks or allocates |
| `Sources/MixerCore` | Core Audio wrappers, `TapSession` (one app), `MixerEngine` (which apps need a session) |
| `Sources/Faders` | The menu bar app |

## Checks

```bash
swift run faders-checks
```

The live check plays a tone through the real engine and measures the result. Give it the UID of an output, here the built-in speakers. `quiet` plays the tone at -66 dB, too soft to hear:

```bash
open -n --stdout /tmp/faders-live.txt build/Faders.app --args --live-check BuiltInSpeakerDevice quiet
```

## Known limits

- All tabs of a browser share one slider.
- An app that chose an output in its own settings still takes its level from the main output. Pick that output for it in Faders to give it a level of its own.
- An app that is at 100% on one output and quieter on the next can be loud for a moment when you switch.
- Apps that are not at 100% are played back in stereo, slightly later than normal.
- An adjusted app that has been quiet for 30 seconds may lose the first moment of its next sound, while the output starts up.
- Sound moved to another device follows that device's own volume. If the device is unplugged, the app returns to the main output until it is back.
- macOS does not let other apps switch AirPods noise control or Conversation Awareness, so "Modes…" opens their settings.
- FaceTime and phone calls are not listed, since replaying them breaks echo cancellation. Other call apps are listed but may echo if you change them during a call on speakers.
- Faders uses two private macOS functions: one to read the audio permission, one to match Safari's sound to Safari. It cannot go on the App Store as is.
- The app is signed on the Mac that builds it and is not notarized, so build it yourself rather than copying it to another Mac.

## License

Copyright © 2026 Viacheslav Yarovikov. Licensed under the [GNU General Public License v3.0](LICENSE): you may use, change and share Faders, but versions you share must stay open under the same license.
