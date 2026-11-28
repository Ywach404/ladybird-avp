# Rust crates for the visionOS simulator: notes

Facts first (dated), then decisions. Build script:
`scripts/build-rust-xrsimulator.sh`. Patches: `patches/rust/`.

## 2026-11-27: toolchain

- At first this machine had no Rust at all: no `rustc`, `cargo` or `rustup`
  on PATH, no `~/.cargo` or `~/.rustup`, nothing from Homebrew, mise, asdf
  or nix.
- Then installed: `~/.cargo/bin/rustup`, toolchain 1.98.0 (minimal
  profile), target `aarch64-apple-visionos-sim`. Added in this pass to the
  same toolchain: `clippy` and `rustfmt` (rustup fetched them on its own
  the first time it ran inside the upstream tree, which names them in
  `rust-toolchain.toml`) and `rust-src` (only for the optional
  `BUILD_STD=1`). `~/.cargo/bin` is not on PATH in
  every shell; the script sources `~/.cargo/env`.
- `rustc 1.98.0 (88d9e12ae 2026-08-18)`, LLVM 22.1.8, host
  `aarch64-apple-darwin`. Upstream pins it in `rust-toolchain.toml`
  (`channel = "1.98.0"`).
- `aarch64-apple-visionos-sim` is Tier 2 without host tools, std ✓, in
  the 1.98.0 platform support table
  (doc.rust-lang.org/1.98.0/rustc/platform-support.html): std is prebuilt,
  `rustup target add` installs it, no nightly needed. rustc reads
  `XROS_DEPLOYMENT_TARGET` (default 1.0) and `SDKROOT`.
  `rustc --print deployment-target --target aarch64-apple-visionos-sim`:
  `XROS_DEPLOYMENT_TARGET=1.0`.

## 2026-11-27: the crates

The workspace (`third_party/ladybird/Cargo.toml`) has 36 members. CMake
turns 18 of them into static libraries through `import_rust_crate()` in
`Meta/CMake/rust_crate.cmake`. The rest are rlibs those pull in, apart from
`libjs_embedding_headers`, which is built only for the headers its build
script writes. Not for the app: `rust_echo_server` (Tests/LibIPC), the
`webrtc-test` binary of `ladybird_webrtc` (feature `test-tools`, the only
path to cpal, coreaudio-sys and bindgen), `Meta/RustLints`.

Command: `scripts/build-rust-xrsimulator.sh`, with all seven patches. Xcode
27.0 beta, SDK `XRSimulator27.0.sdk`.

| crate | features | result | seconds, clean |
|---|---|---|---|
| libgc_rust | allocator | built | 5 |
| libtextcodec_rust | allocator | built | 2 |
| libunicode_rust | allocator, idna | built | 5 |
| libregex_rust | allocator | built | 3 |
| liburl_rust | allocator | built | 4 |
| libxml_rust | allocator | built | 2 |
| libdns_rust | allocator | built | 2 |
| libgfx_rust | allocator | built | 7 |
| libipc_rust | allocator, cpp_transport | built | 1 |
| libimagedecoders_rust | allocator, panic=unwind | built | 6 |
| libcompositing_rust | allocator | built | 7 |
| libwebcommon_rust | allocator | built | 2 |
| libwasm_engine | allocator, capi | built | 9 |
| libjs_embedding_headers | (rlib) | built | 2 |
| libjs_rust | no default, allocator | built | 19 |
| libweb_bindings_rust | no default, allocator | built | 73 |
| libweb_content_blocker_rust | allocator | built | 11 |
| compositor_core | allocator | built | 8 |
| webrtcclient_service | allocator | **blocked** | 3 |

17 of the 18 static libraries the app needs are built; the one left is
WebRTC, which the script now builds only when named
(`scripts/build-rust-xrsimulator.sh webrtcclient_service`), so a default
run exits 0.

Run 7 (all seven patches, from a new tree) and run 8 (`BUILD_STD=1`):
both exit 0, 188 s and 182 s wall.

### JS JIT off, Wasm JIT compiled in and off

- JS: the cargo feature behind `ENABLE_JS_JIT` is `jit`, a default feature
  of `libjs_rust` and `libweb_bindings_rust`. CMake imports both with
  `NO_DEFAULT_FEATURES` and adds `jit` only when `ENABLE_JS_JIT` is on, so
  `-DENABLE_JS_JIT=OFF` drops it, `libjs_jit` (the compiler crate) leaves
  the dependency graph and `src/jit/disabled.rs` stands in for the JIT.
  The script passes `--no-default-features --features=allocator` to match.
  Checked in both builds: `nm` finds 0 `libjs_jit` symbols in
  `liblibjs_rust.a` and in `liblibweb_bindings_rust.a` (the 22 symbols
  under `libjs_rust::jit` are the stubs of `disabled.rs`), and no archive
  references `pthread_jit_write_protect_np` or `sys_icache_invalidate`.
- Wasm: `libwasm_jit` is an unconditional dependency of `libwasm_engine`,
  with no feature to drop it. It compiles for visionOS as it is (1521
  `libwasm_jit` symbols in `liblibwasm_engine.a`). The cfg in
  `Engine/src/runtime/jit.rs` that ANDs into `options.enabled` lists only
  linux, macos and windows, so on visionOS the Wasm JIT is off at compile
  time, whatever `LIBWASM_JIT` says.

- From nothing (`build/rust-src` and `build/rust-xrsimulator` deleted:
  export, patches, bindings generation, every crate, the checks): 185 s
  wall (run 6, six patches; it then still built webrtcclient_service by
  default and so exited 1). With `BUILD_STD=1`, std included: 200 s wall.
- Archive sizes, default build: libweb_bindings_rust 110,279,368,
  libjs_rust 39,251,712, the others 18 to 28 MB each (each carries its own
  copy of the prebuilt std). With `BUILD_STD=1`: libweb_bindings_rust
  92,099,984, libjs_rust 23,636,312, the others 2.9 to 12.2 MB.
- `Cargo.lock` in the patched copy is byte identical to upstream's after
  the builds (`cmp`).
- The Wasm interpreter is in: the libwasm_engine build script prints
  `cargo:rustc-cfg=wasm_interpreter`, and the archive holds its assembled
  `interpreter.o`.

### webrtcclient_service: blocked on nix 0.26.4

Not ring. `webrtc-util 0.17.3` depends on `nix 0.26.4` for every target
except Windows (`[target."cfg(not(windows))".dependencies.nix]`), only for
`getifaddrs` in `src/ifaces/ffi/unix`. nix 0.26 has no `visionos` arms:
58 errors, mostly `unresolved import crate::errno::Errno` (its errno module
lists Apple OSes by name), plus `missing field sin_len`, `no field
d_fileno on type dirent`. 0.26.4 is the last 0.26 release, so a fix is a
vendored nix with visionOS added to its Apple cfgs, swapped in through
`[patch.crates-io]` in the workspace manifest. WebRTC is not part of L0, so
this waits.

### Load commands

Checked by the script with `otool -l` on every archive member.

**Every member is platform 12, minos 26.0 only with `BUILD_STD=1`.** By
default 391 members per archive, the prebuilt std, are platform 12 but
minos 1.0.

- Default build: every object is platform 12 (XROS_SIMULATOR). Ladybird's
  own objects and the assembled interpreters are minos 26.0. The 391
  objects of the prebuilt std in each archive (std, core, alloc,
  compiler_builtins with 229 objects, panic_abort, unwind, libc, gimli,
  addr2line, object, miniz_oxide, hashbrown, std_detect and the like) are
  minos 1.0, which is what rustup's std is built for.
- `BUILD_STD=1`: every object in all 17 archives is platform 12, minos
  26.0 (for example libweb_bindings_rust 444 of 444, libjs_rust 224 of
  224).
- No archive has an `LC_LINKER_OPTION`, so none asks for a framework.
  `nm -u` shows no Objective-C class, AppKit, CoreFoundation, QuartzCore,
  IOSurface or AVFoundation symbol (the only matches are mangled Rust
  names). The Compositor's `core_animation` module, which links QuartzCore,
  AVFoundation, CoreFoundation and libobjc, is `cfg(target_os = "macos")`
  and drops out.

### Failures on the way, and the patches they produced

Run 0, no patches: 13 built, 4 failed.

- libjs_rust and libwasm_engine (and libweb_bindings_rust through
  libjs_rust): the build scripts emitted ELF assembly,
  `interpreter.S:11:22: error: unexpected token in '.section' directive`
  (`.section .data.rel.ro`, `.note.GNU-stack`). Both matched `"macos" |
  "ios"` for Mach-O. **0001**, **0002**.
- webrtcclient_service: nix, as above.

Run 1, patches 0001 to 0004: the assembler errors gone, then `-Dwarnings`:

- libwasm_engine: `field trap_exit is never read` (jit.rs:686). Only the
  per-OS `redirect_fault()` arms read it, and visionOS has none. **0006**.
  Patch 0002's `instruction_pointer()` change was needed for the same
  run: without it the unix fault handler has no arm for visionOS.
- libjs_rust: `method clear_call_caches is never used`
  (bytecode/executable.rs:2048). Its one caller is behind
  `cfg(feature = "jit")`. This one is not about visionOS: any build with
  the JS JIT off and `-Dwarnings` fails here. **0005**.

Run 2, patches 0001 to 0006, clean: libweb_bindings_rust failed on
`variants ArrayBuffer, SharedArrayBuffer, and ArrayBufferView are never
constructed`. Cause: `LIBWEB_RUST_BINDINGS` was unset, so the crate built
without `cfg(web_idl_bindings)`, a smaller crate than the one CMake builds.
Fixed in the script, not by a patch: it runs the two Python generators
CMake runs (`generate_libweb_css_numeric_factory_methods.py`, then
`generate_libweb_bindings.py` over the 754 IDL files `idl_files.cmake`
lists), which writes a 5,232,065 byte `RustBindings.rs` in 2.8 s, and
exports `LIBWEB_RUST_BINDINGS`. Then it built.

Also found in the script, not upstream: `import_rust_crate(... PANIC_UNWIND)`
sets `CARGO_PROFILE_RELEASE_PANIC=unwind` for libimagedecoders_rust; the
first runs missed it. Fixed and rebuilt.

## The patches

All written against upstream paths, applied with `patch -p1` to the
exported copy in `build/rust-src`, never to `third_party/ladybird`. Every
one applies cleanly to the pin (`patch --dry-run`).

| patch | file | why |
|---|---|---|
| 0001 | Libraries/LibJS/Rust/build.rs | Mach-O for every Apple OS (vendor test), not macos and ios only |
| 0002 | Libraries/LibWasm/Engine/build.rs, src/runtime/interpreter.rs | same for Wasm; Darwin `instruction_pointer()` on every Apple OS |
| 0003 | Meta/CMake/rust_crate.cmake | also export `XROS_DEPLOYMENT_TARGET` when `CMAKE_SYSTEM_NAME` is visionOS |
| 0004 | Libraries/LibWeb/Rust/src/render_state/clock/hover.rs | Darwin `CLOCK_MONOTONIC` (6) on every Apple OS; 1 is no clock on Darwin |
| 0005 | Libraries/LibJS/Rust/src/bytecode/executable.rs | `clear_call_caches()` only with the jit feature |
| 0006 | Libraries/LibWasm/Engine/src/runtime/jit.rs | allow `trap_exit` unread where no `redirect_fault()` arm exists |
| 0007 | AK/Rust/src/stack.rs | read the thread's stack bounds (`pthread_get_stackaddr_np`) on every Apple OS |

Seen failing before the fix: 0001, the build.rs half of 0002, 0005, 0006.
Read from source, not seen failing: the `instruction_pointer()` half of
0002 (it was applied before the run that would have shown it), 0003 (for
the eventual CMake build; the script sets the variable itself), 0004 and
0007, which compile either way and change run time behaviour. With 0007,
`liblibgc_rust.a` references `pthread_get_stackaddr_np`.

Without 0007, AK's `thread_stack_lowest_address()` returned None on
visionOS and `stack_limit()` guessed a mebibyte below its caller. Every
service in this port runs on a thread of its own, whose real stack may be
smaller than that guess, so an overflow could become a crash rather than a
caught error.

Still different from macOS on visionOS, read from source and left alone:
LibGC skips the `VM_MAKE_TAG` memory tag and uses `MADV_DONTNEED` where
macOS uses `MADV_FREE_REUSABLE` / `MADV_FREE_REUSE` (LibGC `os.rs`);
`Mod_PlatformCtrl` is Ctrl, not Cmd (LibCompositing `ipc_types.rs`); the
scrollbar's inverting modifier is Shift, not Alt (Compositor
`context_state`); the WebGL vendor strings of the WebKit mode are not the
Apple ones; the Compositor has no window server (`window_server/mod.rs`
returns None off macOS and Windows), so presentation on visionOS needs a
path of its own.

## CMake cache for the eventual Ladybird configure

```
-DCMAKE_SYSTEM_NAME=visionOS
-DCMAKE_OSX_SYSROOT=<full path of XRSimulator.sdk>   # becomes SDKROOT for rustc and cc
-DCMAKE_OSX_ARCHITECTURES=arm64
-DCMAKE_OSX_DEPLOYMENT_TARGET=26.0                   # with 0003, becomes XROS_DEPLOYMENT_TARGET
-DRUST_TARGET_TRIPLE=aarch64-apple-visionos-sim      # else rust_crate.cmake takes the host triple
-DENABLE_JS_JIT=OFF                                  # defaults ON for Apple arm64
-DBUILD_SHARED_LIBS=OFF
-DLADYBIRD_BASELINE_CPU_TARGET=OFF                   # a cross build then passes no -Ctarget-cpu
```

Outside the cache:

- `RUSTUP_TOOLCHAIN=1.98.0` in the build's environment. rustup finds
  `rust-toolchain.toml` by walking up from the current directory, and cargo
  runs in the CMake binary dir, which in this repo is outside the upstream
  tree.
- `LLVM_LIBC_INCLUDE_DIR` must resolve (`find_path ... REQUIRED` in
  `check_for_dependencies.cmake`): the vcpkg `llvm-libc` port, not in the
  xrsimulator install yet. The Rust side does not need it, since CMake sets
  `LADYBIRD_LINKS_AK=1` and AK's build script then compiles nothing.
- For minos 26.0 on the std objects too, `rust_crate.cmake` would have to
  pass `-Zbuild-std=std,panic_abort` with `RUSTC_BOOTSTRAP=1`; see the
  decisions below.

## What the script runs per crate

The environment `rust_crate.cmake` builds, with this target:
`RUSTUP_TOOLCHAIN=1.98.0`, `XROS_DEPLOYMENT_TARGET=26.0`,
`SDKROOT=<XRSimulator27.0.sdk>`, `LADYBIRD_LINKS_AK=1`,
`CC_/CXX_/AR_aarch64_apple_visionos_sim` and
`CARGO_TARGET_AARCH64_APPLE_VISIONOS_SIM_LINKER` from `xcrun --sdk
xrsimulator`, `CARGO_TARGET_AARCH64_APPLE_VISIONOS_SIM_RUSTFLAGS=-Dwarnings`,
`CARGO_PROFILE_RELEASE_PANIC`, `FFI_OUTPUT_DIR`, `PYTHON`,
`LIBWEB_RUST_BINDINGS`; then

```
cargo rustc --lib [--no-default-features] --features=<...> \
  --target=aarch64-apple-visionos-sim --package <crate> \
  --manifest-path build/rust-src/<dir>/Cargo.toml \
  --target-dir build/rust-xrsimulator/cargo/build --release \
  -- -Cdefault-linker-libraries=yes --emit=dep-info
```

Output: `build/rust-xrsimulator/cargo/build/aarch64-apple-visionos-sim/release/*.a`
(`cargo/build-std/...` with `BUILD_STD=1`), logs in
`build/rust-xrsimulator/logs/`.

## Decisions

- **Vendor, not OS lists.** Every patched site means "Darwin", and
  `target_vendor = "apple"` says it once for visionOS, iOS and the device
  target alike, where adding `"visionos"` to each list would need doing
  again for the next Apple OS.
- **The script exports the pinned tree with `git archive` and patches the
  copy.** Nothing local in the checkout leaks in, and upstream is never
  edited. Because `git archive` stamps every file with the commit time, a
  file that a dropped patch reverts would look older than its object, so a
  new tree wipes the cargo target dir.
- **The LibWeb bindings are generated, not patched around.** Silencing the
  dead code would have built a crate CMake never builds; running the same
  two Python generators builds the one it does.
- **Prebuilt std stays the default; `BUILD_STD=1` is there when wanted.**
  The minos 1.0 std objects are platform 12 and link into a 26.0 binary
  (tested: a C object built for `arm64-apple-xros1.0-simulator` links into
  a 26.0 executable with no message, while one built for 27.0 draws
  `ld: warning: object file ... was built for newer 'visionOS-simulator'
  version (27.0) than being linked (26.0)`). `-Zbuild-std`
  under `RUSTC_BOOTSTRAP=1` is an unstable flag on a stable compiler; it
  makes every object 26.0 and roughly halves the archives, at 30 s more
  build. Which one the app links is decided at the link step.
- **WebRTC waits.** Vendoring nix for one `getifaddrs` call is not L0 work.
