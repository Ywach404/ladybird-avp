# visionOS simulator, Apple silicon. Based on vcpkg's community arm64-visionos
# triplet, with the simulator sysroot and an explicit target.
#
# VCPKG_CMAKE_SYSTEM_NAME visionOS makes VCPKG_TARGET_IS_VISIONOS true in
# ports; the vcpkg tool routes it through scripts/toolchains/ios.cmake.
set(VCPKG_TARGET_ARCHITECTURE arm64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE static)
set(VCPKG_CMAKE_SYSTEM_NAME visionOS)
set(VCPKG_OSX_SYSROOT xrsimulator)
set(VCPKG_OSX_ARCHITECTURES arm64)

# The deployment target is carried as a full --target triple, not
# VCPKG_OSX_DEPLOYMENT_TARGET. vcpkg's get_cmake_vars appends CMake's
# per-platform deployment flag followed by the version, and for visionOS
# CMake's flag is the template "--target=<ARCH>-apple-xros<VERSION_MIN>",
# which vcpkg does not expand. A literal triple works for every build
# system (CMake, make, meson, gn via the skia port's ios_target_triple).
set(_xr_target "--target=arm64-apple-xros26.0-simulator")
set(VCPKG_C_FLAGS "${_xr_target}")
set(VCPKG_CXX_FLAGS "${_xr_target}")
set(VCPKG_LINKER_FLAGS "${_xr_target}")
unset(_xr_target)

# vcpkg's autotools helper only knows ios and osx when it picks --host, so a
# visionOS build would configure as native and then fail trying to run its
# test programs. A darwin host keeps platform fragments such as ICU's
# mh-darwin, and differs from the build triplet (aarch64-apple-darwin), which
# is what tells configure it is cross compiling.
set(VCPKG_MAKE_BUILD_TRIPLET "--host=arm64-apple-darwin")

# Keep pkg-config inside vcpkg's tree. vcpkg only sets PKG_CONFIG_PATH, so
# pkg-config still falls back to its built-in search path, which on this Mac
# is Homebrew's. In a cross build that hands macOS headers and dylibs to the
# target: harfbuzz (meson) found Homebrew's freetype2, and freetype (CMake)
# found Homebrew's brotli. An empty PKG_CONFIG_LIBDIR removes the fallback;
# the triplet is only included for target builds, so host tools are
# unaffected.
set(ENV{PKG_CONFIG_LIBDIR} "/var/empty")

# The spike only needs release libraries; a debug pass doubles every build.
set(VCPKG_BUILD_TYPE release)

# CMake builds every executable as an app bundle on Apple's embedded
# platforms, and ports that also build command line tools (libwebp's
# img2webp and webpmux) then fail at configure: "install TARGETS given no
# BUNDLE DESTINATION". Plain executables are what a port's tools are.
set(VCPKG_CMAKE_CONFIGURE_OPTIONS -DCMAKE_MACOSX_BUNDLE=OFF)
