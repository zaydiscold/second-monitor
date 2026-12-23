# Second Monitor for Mac: where this is going

The Mac is the host. Any computer with a browser becomes an extra screen, on
whichever side you put it. First user: a Windows work laptop, on the left.

Started from [DarkFlamex1/second-monitor](https://github.com/DarkFlamex1/second-monitor)
(Linux only). Everything for the Mac lives in this folder, `mac/`.

## What it has to be

- Fast enough that you forget the network is there. The Wi-Fi is a given, so work around it.
- Exact: once the picture is still, every pixel is the same as on the Mac.
- Light: small program, little memory, little processor time.
- Solid: a Wi-Fi hiccup, a busy video chip or a closed lid is not a problem.
- Written in [Blood](https://blood-lang.org), all of it that can be.

## Two versions, one judge

| | Where | State |
|---|---|---|
| Swift | `Sources/` | The one to beat. Kept as a fallback |
| Blood | `blood/app` | In daily use, with our own codec at both ends since 22 December, 16:15. `./build.sh --blood --install` |
| Blood tile packer | `blood/tiles` | Works on its own and in both versions. Under review |
| Blood codec | `blood/codec` | In the Blood app and in the page |
| Blood unpacker for the browser | `blood/page` | Works on its own. No longer needed where the codec runs |

Both versions serve the same page and take the same arguments in test mode, so
the tools in `tools/` measure both in the same way.

## Now

- [x] Blood program: network, encryption hand-off, video, settings, creating the screen, menu
- [x] First exact picture in Chrome
- [x] Every connection test passes
- [x] Real screen on the real laptop: installed since 22 December, 15:22. The Swift app is kept in `~/Developer/second-monitor-backups/`
- [x] Numbers next to the Swift version: delay, size, memory, processor time
- [x] Review of the tile packer, and repairs: 810,000 hostile squares, no wrong pixel
- [ ] A cure for the lag while this Mac downloads something, see below
- [x] A codec of our own that remembers the last picture: `blood/codec`

## Next

- [ ] Replace the Swift version once the Blood one is ahead or level everywhere
- [x] Push it to the fork, with the comparison, losses included: see the README
- [x] The codec on the processor: less than half the instructions while scrolling, a third of the data
- [ ] New pages on a fast connection: 13.7 ms against 10.8 in Swift
- [ ] A film that starts as the page opens: its first second stutters
- [ ] When the video chip stalls: small JPEG pieces instead of a software encoder, see below
- [ ] Offer it to the original project
- [ ] Send what we learned to the Blood project: each with a small program that shows it. They take issues, not outside pull requests
- [ ] More screens: the old Intel Mac, a Raspberry Pi

## What we tried, and what came of it

- Video for everything: blurry text and slow for small changes. Small changes now go as exact pixels, and only big ones as video.
- Waiting for an answer before the next picture: choppy on uneven Wi-Fi. Now a few may be on their way at once, as many as the connection takes without a queue.
- Letting the radio sleep: the next change then waits for it to wake. A few bytes every 50 ms keep it up.
- Trusting the video chip to answer: other programs can keep it busy for seconds. After 300 ms the processor takes over; sooner made short waits worse.
- Writing the Mac parts through Blood's own Objective-C package: outside projects cannot use it in this version. A thin layer of C in `blood/app/apple` does what only Apple's compiler can, and creating the screen is done from Blood directly.
- Passing points and sizes to Apple as structs from Blood: numbers arrived damaged, and we took it for a bug in Blood. It was ours: such a parameter needs `move`, or C gets a pointer.
- The lag on the real Wi-Fi: this Mac's own downloads. They fill the router's queue towards the Mac, and the laptop's answers wait in it. Same connection, seconds apart: round trip 9 ms while quiet, about 1000 ms while downloading.
- Marking our packets for the fast lane of the Wi-Fi (DSCP): works for pings, 30 ms instead of 1100, because their answers carry the mark too. The laptop's answers do not, so on the real connection it made no difference we could measure. Kept, as it costs nothing.
- Counting on the round trip: late answers held back pictures and lowered the quality though the pictures were on time. The app now goes by the way there alone.
- The codec in the app, first try: worse than before on weak Wi-Fi. The first picture went out as video, so the page never had the exact picture that later messages build on, and every scroll needed a whole page again. Now one large message is allowed every so often to catch up.
- The first picture had to fit in 120 KB: a page of text needs about 160. Now 400 KB.
- Counting pictures to decide when to try exact pixels again: fine in tests at 60 a second, half a minute on a calm screen. It is a time now.
- Starting Apple's video encoder first: everything waited 300 ms for it. It starts on its own thread, after the picture.
- The search for movement looked at pixels one by one: 9 ms for a page. Four at once, without the flat parts, and fewer samples of large changes: 5 ms, same size.
- Remembering two colours for every neighbourhood, each with a short tag: a third less data for tabs, a fifth less for first pages, at the same speed. A bigger table without tags did not help.
- Keeping the coder in registers, new content in its own function, and one multiplication per colour carried along with the neighbours: that is where the speed came from.
- When the video chip stalls (tried in Swift): pictures as small JPEG pieces beat the switch to a software encoder in all four tests, 22 to 26 ms against 32 to 39, and the slowest one in twenty two to three times quicker. It costs more data waiting to go out. Not in the Blood version yet.
- Slow starts of up to 8.5 seconds, 4 of 20 in the Swift version on weak Wi-Fi. Not seen in Blood: 0.5 seconds at most in 36 starts.
- Installing without starting the app again: the screen stayed dark. `build.sh --install` now reopens it if it was running.
- Two series of measurements at once share one lock and take twice as long. One at a time.
- Sharing one port between IPv4 and IPv6: macOS then refuses the mark. IPv4 only.

More on displays: [docs/macos-virtual-display-findings.md](docs/macos-virtual-display-findings.md).
More on the codec: [blood/codec/STATUS.md](blood/codec/STATUS.md).
