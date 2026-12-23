# Second Monitor for Mac

Turns any computer with a browser into an extra display for a Mac. The other
computer (Windows, Linux, another Mac) installs nothing: it opens a page.

This is the Mac counterpart of the Linux program in the folder above. It shares
the idea (send only what changed, make it exact once it is still) but no code,
as macOS makes and reads screens in a completely different way.

## Install

There are two versions with the same page and the same features. The one written in
[Blood](https://blood-lang.org) is the faster one and the one in daily use:

```bash
cd mac && ./build.sh --blood --install      # needs Blood 0.0.19, Xcode, a Rust toolchain (for its linker) and macOS 15
cd mac && ./build.sh --install              # the Swift version: needs Xcode and macOS 14
```

With Blood installed the Swift version gets the packer in `blood/tiles` as well, and then needs macOS 15 too.

Open **Second Monitor** and allow it under System Settings > Privacy & Security >
Screen & System Audio Recording. macOS may also ask about "bypassing the private
window picker", and repeats that question from time to time.

## Use

1. On the other computer, open the address the app shows, such as `https://192.168.1.20:7443`.
2. Continue past the certificate warning. The Mac makes its own certificate, which no browser knows.
3. Press **Allow** on the Mac if both show the same number. This is needed once per browser.
4. Press **Fill the screen**, or keep it in a window. The extra screen always takes the shape of the
   part of the browser you can see, so there are no black bars.

### More than one screen

Every computer that opens the address becomes a screen of its own, each with its own size, sharpness
and place. A computer with two monitors can be two screens: open `https://192.168.1.20:7443/?screen=2`
in a second window. The app lists them all; choose there on which side each one goes.
A slow computer does not hold up the others.

A computer that is only a screen, such as a Raspberry Pi, can open the page by itself at start.
This trusts the Mac's own certificate and no other, so there is no warning to click through:

```bash
mac=192.168.1.20:7443
key=$(openssl s_client -connect $mac </dev/null 2>/dev/null | openssl x509 -pubkey -noout |
      openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64)
chromium --kiosk --user-data-dir="$HOME/.second-monitor" \
         --ignore-certificate-errors-spki-list="$key" "https://$mac"
```

Run the middle command once, on your own network, and keep the key it prints. Not yet tried on a real Pi
or an old Intel Mac; slow devices were imitated by making the page wait 40 ms for every picture.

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
| Changes, Blood version | A codec of our own, `blood/codec`. Both ends keep the same picture, so scrolling is a movement and a few new lines. Every pixel is exact, also while things move |
| Films, Blood version | When that would take too many bytes: hardware H.264, made exact 120 ms after an area stops changing |
| Swift version | Up to about a tenth of the screen goes out as exact pixels. Anything larger is H.264, made exact in the same way |
| Pointer | Sent apart from the picture, 120 times a second |
| Slow network | The page confirms every picture. Only a few may be under way; newer ones replace those that would have to wait, and the video rate drops |
| Wi-Fi dozing off | Radios sleep after a short silence, which delays the next change. A few bytes 20 times a second keep them awake |
| Slow computer | How long it takes to show a picture is measured apart from the network, and pictures are made just in time for it |
| Interruptions | The screen stays for 30 seconds, so windows do not jump during a short drop. The page reconnects by itself |

### The part written in Blood

| | |
|---|---|
| `blood/app` | The whole app. A thin layer of Objective-C in `apple/` does what only Apple's compiler can |
| `blood/codec` | The codec: built into the app for the Mac, and as WebAssembly (54 KB) for the page |
| `blood/tiles` | Packs changed squares into raw deflate, knowing they are rows of pixels. For browsers that cannot run the codec. If it is missing or refuses a square, Apple's compression does it |
| `blood/page` | Unpacks them in the browser, as WebAssembly |
| `blood/bench` | The judge: checks every result against the system's zlib, then times the contenders in turn |

```bash
cd blood/bench && node corpus.mjs && ./build.sh      # needs ffmpeg and: brew install libdeflate
./judge check tiles.dylib
./judge speed 20 apple libdeflate1 libdeflate6 tiles.dylib
```

`SM_PACKER=apple` starts the app without the Blood packer, to compare the two.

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
node tools/many.mjs                                  # several screens, one of them slow
node tools/bench.mjs 1920 1200 60 4                  # delay, and every pixel compared
node tools/compare.mjs A B --net weak,clean          # two builds in turn over a simulated bad network
(cd blood && blood test codec/core)                  # the codec: exactness, damage, limits
```

`tools/bench.mjs` needs Google Chrome and Node 22 or later. It runs both ends on one
Mac, so it leaves out Wi-Fi and the other computer's own decoder. For the real thing, the app
notes delay and round trip every second:

```bash
log show --last 5m --predicate 'subsystem == "dev.zaydk.SecondMonitor"' --style compact
```
