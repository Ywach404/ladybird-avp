# Ladybird for Vision Pro

A port of the [Ladybird](https://ladybird.org) browser engine to Apple Vision
Pro, running as a native visionOS app. Ladybird is an independent engine with
its own HTML, CSS and JavaScript implementations; nothing here uses WebKit,
Blink or Gecko. This is an unofficial port and is not affiliated with or
endorsed by the Ladybird project.

By A. Cervantez.

## How it works

visionOS does not let an app start other processes, and BrowserEngineKit,
Apple's multi-process route for browsers, is not available on visionOS.
Ladybird is normally a set of cooperating processes, so this port runs every
Ladybird service (the UI host, one WebContent per tab, RequestServer,
ImageDecoder, the Compositor, and the media services) as a thread inside a
single app, connected through the in-process transport Ladybird already uses
for workers.

Making that work meant moving per-process state in LibWeb and the media
services to per-thread state, fitting Ladybird's address space reservations
(the GC heap region and the primitive storage cage) into the 64 GiB a
visionOS app may reserve, and making a page that fills its storage cage fail
with an exception instead of ending the app. JavaScript and WebAssembly run
interpreter only, since visionOS grants no JIT to an app like this.

The browser UI is SwiftUI, talking to the engine through an Objective-C++
bridge (`launcher/ui/LadybirdEngine.mm`). Skia paints each frame on the CPU.

## What works

- Browsing real sites on the headset, with an address bar that also searches.
- Controls in an ornament: back, forward, reload, address, zoom.
- Tabs inside a window, and New Window. Tabs can be reordered, dragged onto
  another window, or dragged out to open in a window of their own.
- A panorama view of a window's tabs side by side, curved around the viewer
  or flat, in narrow or wide columns, each a live page.
- Gaze highlights on links and controls, drawn so they are never clipped.
- Pinch to zoom, and a stepped zoom control.
- Dictation in the address bar and in page text fields.
- Video with sound, including YouTube: FFmpeg decodes VP8, VP9, AV1 (dav1d),
  Opus, Vorbis, FLAC and MP3 in software; AAC goes through AudioToolbox;
  playback goes through RemoteIO and the app's audio session.

## Known limits

- No H.264 or HEVC. Video decoding is software only; VideoToolbox and a GPU
  frame path are not done yet. A site that only offers H.264 plays no video.
- Painting is on the CPU. Skia on Metal is the next rendering step.
- A new window opens beside an existing one, not at the exact point where a
  tab was let go; visionOS 27 offers no way to request that position.
- All tabs share one address space, so the process isolation a desktop
  browser gets from separate WebContent processes is not available.
- No JIT for JavaScript or WebAssembly.
- A page stuck in a script loop cannot yet be ended on its own.
- Audio interruptions and route changes are untested.

## Building

Requirements: a Mac with Apple silicon, Xcode with the visionOS SDK (built
with Xcode 27), CMake, Ninja, Python 3, and rustup with toolchain 1.98.0 and
its visionOS targets:

```sh
rustup toolchain install 1.98.0 --profile minimal
rustup target add aarch64-apple-visionos-sim --toolchain 1.98.0
rustup target add aarch64-apple-visionos --toolchain 1.98.0
```

`ffmpeg` on the Mac is optional; it generates the synthetic media for the
media smoke test.

Ladybird itself is not in this repository. The scripts clone upstream into
`third_party/ladybird/` at the pinned commit, export a clean copy into
`build/`, and apply the patches in `patches/` to that copy. Upstream is never
edited in place.

Simulator (the default platform):

```sh
scripts/build-deps-xrsimulator.sh       # vcpkg dependencies (Skia, FFmpeg, ICU, ...)
scripts/build-ladybird-xrsimulator.sh   # Ladybird's libraries, with the patches applied
scripts/browser-xrsimulator.sh          # build the app, install and launch it in the booted simulator
```

Apple Vision Pro:

```sh
PLATFORM=xros scripts/build-deps-xrsimulator.sh
PLATFORM=xros scripts/build-ladybird-xrsimulator.sh
scripts/browser-xros.sh                 # build, sign, install and launch on a connected headset
```

Device builds are signed with your own Apple Development identity and a
provisioning profile for the app's bundle identifier. Pass `TEAM=` and
`PROFILE=` to override what `scripts/build-app.sh` finds in your keychain.
The profile must grant `com.apple.developer.kernel.extended-virtual-addressing`,
or WebContent cannot reserve its heap. The app is launched detached, since
attaching a debugger breaks the compositor connection on visionOS.

The first dependency and engine build takes a long time.

## Layout

- `patches/`: changes to Ladybird, its Rust crates and its vcpkg ports,
  applied by the build scripts. `patches/README.md` describes each one.
- `launcher/`: the single-process launcher (`ServiceThreads.cpp`) and the
  app's entry point.
- `launcher/ui/`: the SwiftUI browser and the engine bridge.
- `scripts/`: dependency, build, run and smoke test scripts.
- `tests/`: smoke pages and scripted UI sessions.

## Credits and licence

The browser engine is [Ladybird](https://github.com/LadybirdBrowser/ladybird),
by the Ladybird contributors, under the BSD 2-Clause licence. Its copyright
headers are kept exactly as they are in every patched file.

This port is by A. Cervantez. See `LICENSE`.
