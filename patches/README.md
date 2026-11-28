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
simulator build of its libraries, applied after `rust/` by
`scripts/build-ladybird-xrsimulator.sh` to a copy in `build/ladybird-src`.
Reasoning in `docs/decisions.md`.
