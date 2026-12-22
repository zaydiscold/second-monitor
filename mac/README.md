# Second Monitor for Mac

Turns any computer with a browser into an extra display for a Mac. The other
computer (Windows, Linux, another Mac) installs nothing: it opens a page.

This is the Mac counterpart of the Linux program in the folder above. It shares
the idea (send only what changed, make it exact once it is still) but no code,
as macOS makes and reads screens in a completely different way.

## Install

Needs macOS 14 or later and Xcode.

```bash
cd mac && ./build.sh --install
```

Open **Second Monitor** and allow it under System Settings > Privacy & Security >
Screen & System Audio Recording. macOS may also ask about "bypassing the private
window picker", and repeats that question from time to time.

## Use

1. On the other computer, open the address the app shows, such as `https://192.168.0.34:7443`.
2. Continue past the certificate warning. The Mac makes its own certificate, which no browser knows.
3. Press **Allow** on the Mac if both show the same number. This is needed once per browser.
4. Press **Fill the screen**, or keep it in a window. The extra screen always takes the shape of the
   part of the browser you can see, so there are no black bars.

### Windows that cross from one screen to the other

macOS cuts a window off at the edge between screens unless **Displays have separate Spaces** is off
(System Settings > Desktop & Dock > Mission Control; log out and in afterwards). This holds for every
monitor, not only this one. In return, only one screen has a menu bar, screens change Spaces together,
and an app in macOS full screen leaves the other screen black.

Both computers must reach each other: the same Wi-Fi, a phone hotspot, or a
Thunderbolt/USB4 or Ethernet cable between them. Guest and office Wi-Fi often
keeps devices apart; use a cable or a hotspot there.

| On the page | |
|---|---|
| `F` or double click | Full screen |
| `+` `-` | Larger text, or more space |
| `S` | Statistics |

It is view only. Keep using the Mac's keyboard and mouse.

## How it works

| Step | |
|---|---|
| Screen | `CGVirtualDisplay`, a private Apple class. macOS treats it as a real monitor and removes it if the app ends in any way |
| Reading | ScreenCaptureKit, which also reports what changed |
| Small changes | Up to about a tenth of the screen goes out as exact pixels, with no video involved |
| Large changes | Hardware H.264. 120 ms after an area stops changing, exact pixels replace it |
| Pointer | Sent apart from the picture, 120 times a second |
| Slow network | The page confirms every picture. Only a few may be under way; newer ones replace those that would have to wait, and the video rate drops |
| Wi-Fi dozing off | Radios sleep after a short silence, which delays the next change. A few bytes 20 times a second keep them awake |
| Interruptions | The screen stays for 30 seconds, so windows do not jump during a short drop. The page reconnects by itself |

### Security

- Encrypted. Only private, link-local and Tailscale addresses are answered.
- A new browser sees nothing until someone presses Allow on the Mac. Its secret is stored as a hash.
- Pages from other sites cannot connect. Addresses without `https://` are redirected.
- **Also allow connections without encryption** is for browsers that refuse to continue past the warning. Others on the same Wi-Fi can then watch. It uses the next port, and JPEG instead of video.

## Tests

```bash
swift test --scratch-path .build-test                # logic
SM_DISPLAY=1 swift test --filter testRealScreen      # makes a real screen; displays flicker
swift build -c release
node tools/connection.mjs                            # who gets in, and bad behaviour
node tools/fit.mjs                                   # no black bars, at any window size
node tools/bench.mjs 1920 1200 60 4                  # delay, and every pixel compared
```

`tools/bench.mjs` needs Google Chrome and Node 22 or later. It runs both ends on one
Mac, so it leaves out Wi-Fi and the other computer's own decoder. For the real thing, the app
notes delay and round trip every second:

```bash
log show --last 5m --predicate 'subsystem == "dev.zaydk.SecondMonitor"' --style compact
```
