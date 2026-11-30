Patches against upstream Ladybird at the pinned commit, applied by script.

`vcpkg-overlay/`: patches to `Meta/CMake/vcpkg/overlay-ports`, applied by
`scripts/build-deps-xrsimulator.sh` to a copy in `build/overlay-ports`.

`vcpkg-registry/`: patches to vcpkg's own ports (`ports/<name>/` in the
vcpkg tree at Ladybird's baseline) for ports upstream does not overlay. The
script exports each named port at the version Ladybird pins and applies the
patch to that copy, so the patches also apply to `build/vcpkg` with
`patch -p1`. A port upstream already overlays is patched under
`vcpkg-overlay/` instead; the script refuses the other route.

`rust/`: patches to upstream's Rust crates and `Meta/CMake/rust_crate.cmake`,
applied by `scripts/build-rust-xrsimulator.sh` to a copy in `build/rust-src`.
Findings and reasoning in `rust/NOTES.md`.

`ladybird/`: patches to Ladybird's own CMake and C++ for a visionOS
build of its libraries (simulator and device), applied after `rust/` by
`scripts/build-ladybird-xrsimulator.sh` to a copy in `build/ladybird-src`
(`build/ladybird-src-xros` with `PLATFORM=xros`).
Reasoning in `docs/decisions.md`.

0006 runs the services as threads on visionOS: LibWebView hands each
connected helper launch to a launcher the app installs
(`Process::set_in_process_service_launcher`), a service thread takes its
transport from `IPC::set_startup_transport_for_current_thread`, and the
process globals two services would collide on are kept first-wins or turned
off (one WebContent, no site isolation, no spare process). It also adds
`launcher/` to the CMake tree when `LADYBIRD_AVP_LAUNCHER_DIR` is set. 0007
gives visionOS its system font directory and CoreText drawing in the
Compositor. Reasoning for both in `docs/decisions.md`.

0008 to 0010 (and rust 0008) are what a device app container allows and the
simulator never tested: resources inside the `.app`, the standard paths in
the container's `Library/` and `tmp/`, and unlinked temporary files in place
of POSIX shared memory, which the device sandbox denies. Reasoning in
`docs/decisions.md`.

0011, 0012 and rust 0009 fit Ladybird's address space reservations into the
64 GiB a visionOS app can have: the GC heap region reserved alone at an
aligned address, the primitive storage cage at 8 GiB, and zone and column
limits at 512 MiB.

0020 and rust 0020 make the cage's offset mask the 8 GiB cage's own on
visionOS, so a masked offset stays inside the reservation. Rust 0021
checks every WebAssembly memory access on visionOS and reserves no guard
region, at most 1 GiB per memory and 4 GiB for all memories of the
process, so memories fit in the cage and leave half of it to
JavaScript. 0021 opens fonts that only CoreText can draw by name on
visionOS, as on macOS (PingFang, the fallback for Han). Reasoning in `docs/decisions.md`.

Rust 0050 rescales the Compositor's known scroll offsets when the device
pixels per CSS pixel change, so a page zoom keeps each scroll's CSS
position instead of jumping at the next scroll. Upstream code, not
visionOS specific. Reasoning in `docs/decisions.md` (L3).

0051 adds `scroll_viewport_by` to WebContent's IPC, so the visionOS app can
keep a pinch's focus still by scrolling the top-level viewport, with no
wheel event for the page's listeners or a nested scroller to take.
Reasoning in `docs/decisions.md` (L3).

0030 to 0031 and rust 0030 to 0032 stop a page that fills the 8 GiB cage
from ending the app. Ladybird 0030 holds the top 256 MiB of the cage back
for the engine's own storage on visionOS, so a page's ArrayBuffers and
Wasm memories stop at a ceiling below it; rust 0030 takes interpreter
feedback from that reserve and runs an executable without feedback when
even that is full. Rust 0031 and ladybird 0031 make an ArrayBuffer made
from bytes (fetch, Blob, XHR, FileReader, WebSocket, Web Crypto,
`Uint8Array.fromBase64`) throw a RangeError instead of abort, fail a
WebSocket connection whose message cannot be made, and give a document
whose body cannot be read an error message and its load event; rust
0032 does the same for Web Audio and IndexedDB binary keys (a request
fails with an UnknownError). Reasoning, and what each API reports, in
`docs/decisions.md`.

0052 bounds what a page prints to the log on visionOS: newlines escaped,
1000 bytes a message, 20 console or exception lines a second for all
pages together. Reasoning in `docs/decisions.md` (L3).

0040 and rust 0040 let several WebContent threads run pages at once, one
per tab, and let a tab's WebContent end with its thread: LibWeb's
per-process state per thread (`AK_PER_SERVICE_THREAD`), the window
agent's shutdown, a frame completion and render clock per WebContent, the
Paint thread's poster per host thread, and thread exits in place of
process exits. Rust 0041 gives LibGC's freed pages back with the Apple
page protocol on every Apple OS, not macOS only. The audit behind them is
in `docs/decisions.md`.

0060 to 0062 bring media to visionOS. 0060 runs the MediaServer,
AudioServer and VideoDecoderServer as threads, one of each per tab that
plays media as the Hub starts them: each quits its loop where it ended the
process, runs that loop on the stack and lets go of its connections,
mixers and broker before it goes; the state each instance keeps is per
service thread (`AK_PER_SERVICE_THREAD`), the process features included;
the decoder registries keep the first install; `RemoteVideoDecoder`'s
broker is a list that hands over when its thread ends. 0061 adds a
RemoteIO playback backend with the app's audio session (`REMOTE_IO` in
`audio.cmake`), in place of the macOS HAL backend visionOS lacks. 0062
registers the AudioToolbox AAC decoder on visionOS as on macOS. Reasoning,
and the table of what collided, in `docs/decisions.md` (media).
