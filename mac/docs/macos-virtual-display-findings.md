# What macOS really does with virtual displays (macOS 27.2.1, M4 Pro, 2026-12-22)

Found while building the Mac host. Reproduce with `SM_DISPLAY=1 swift test --filter testRealScreen`.

| Finding | Evidence | What we do |
|---|---|---|
| A new `CGVirtualDisplay` comes up as a **mirror** and changes the main screen's resolution | Main went from 1512×982 to 960×600 | Undo mirroring in the same configuration step as the position |
| It comes up in a mode nobody asked for, and the position is judged by that mode's size | Asked for 1920×1200 at x=-1920; got x=-960, overlapping the main screen, even though every call returned success | Pick the mode with `CGConfigureDisplayWithDisplayMode` in the same step, then check size, place and pixels four times in a row |
| Going from normal to Retina modes can get stuck | 60 tries at 1280×800@2x failed after 1920×1200@1x | Create the display afresh after three failed attempts |
| Any window shape works, not only common sizes | 1282×634@2x, 1366×650@1x, 1920×936@1x, 1364×654@2x: about 1 s each | The screen takes the shape of the visible browser area, in whole even points |
| A resized display can refuse a size that a fresh one takes | 1282×634@2x failed 60 times on a used display, worked at once on a new one | As above: create it afresh |
| Time to appear: 1 to 4 s, 9.6 s with a load average above 600 | `SIZE` lines of the test | Page says "Setting up the screen" |

## Video

- Low-latency H.264 (`EnableLowLatencyRateControl`) is hardware (`...h264.rtvc`), though asking it with
  `UsingHardwareAcceleratedVideoEncoder` returns -12900. Creating it with *Require* hardware succeeds. Median 6.2 ms at 1920×1200.
- Its header has `bitstream_restriction_flag=1` and `max_num_reorder_frames=0`, so decoders need not hold pictures back.
- WebCodecs only exists on https pages (or localhost), which is why the app needs a certificate.

## Network

- Plain http to a TLS port shows as "didn't send any data" in Edge and Chrome. A Network.framework framer looks at
  the first byte (0x16 is TLS) and adds TLS with `prependApplicationProtocol`. `passThroughInput` loses the bytes
  already looked at; they have to be delivered with `deliverInputNoCopy`.
- Tailscale Serve takes 8443 on its own address only. That is enough to make a listener on all addresses fail.

## Delay is mostly the radio

Measured 2026-12-22 on the same desk, app idle, `ping` to the router:

| | average | worst |
|---|---|---|
| 2.4 GHz, channel 4, 20 MHz | 23 to 30 ms | 109 to 203 ms |

The app itself adds 0.5 to 11 ms (no network, 1920 pixels wide, 60 Hz). A picture cannot arrive sooner than
the radio lets it, so 5 GHz or a cable does more than any code. The app warns when the Mac is on 2.4 GHz.
