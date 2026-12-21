# libuiohook for Filee on older glibc

This directory contains a modified copy of
[TolikPylypchuk/libuiohook](https://github.com/TolikPylypchuk/libuiohook) tag `2.0.3`
(commit `9e1f4bdd40c841017321849c2cb06d9b23dd8d1c`), the native input hook used by
SharpHook. Filee ships a build of these four libraries:

- `libuiohook.so`
- `libuiohook-x11.so`
- `libuiohook-xrecord.so`
- `libuiohook-wayland.so`

SharpHook 8.0.3's NuGet package ships builds that import up to `GLIBC_2.34`.
Filee's Linux packages target Ubuntu 22.04 / glibc 2.35, but Kylin V10 SP1 and
other domestic desktops still have glibc 2.31 or older. Building this source on
the target glibc keeps the global hook usable there (currently it needs no
symbol newer than `GLIBC_2.8` when built on Kylin V10 SP1). `GLIBC_2.8` is only a
minimum: the same binaries are forward-compatible with newer glibc versions
(2.31, 2.35, 2.39 and later).

## Changes from upstream 2.0.3

- `CMakeLists.txt`: minimum CMake 3.16, no per-target `C_STANDARD` (CMake 3.16
  lacks C17 support; the build passes `-std=gnu17`), `libinput`/`libudev` link
  through their pkg-config `LDFLAGS`, and the xdg-output protocol is generated
  with `wayland-scanner` directly instead of requiring newer ECM and
  `WaylandProtocols` CMake modules.
- `src/linux/compat_xkb.c`, `src/linux/compat_xkb.h`: use a local
  `xkb_utf32_to_keysym` implementation when libxkbcommon is older than 1.0.
- `src/linux/x11/post_event.c`, `src/linux/xrecord/post_event.c`: call that
  compatibility function.
- `src/linux/shared/dispatch_event.c`, `src/linux/shared/input_loop.c`: use the
  libinput API available before 1.19 (legacy pointer-axis events) and `strerror`
  instead of glibc 2.32's `strerrorname_np`.
- `src/linux/shared/uinput_helper.c`, `src/linux/wayland/wayland_helper.c`: use
  `strerror` instead of `strerrorname_np`.
- `src/linux/wayland/monitor_helper.c`: omit the wl_output v4 `name` and
  `description` listener callbacks. libuiohook binds `wl_output` no newer than
  version 2 (`WL_OUTPUT_DONE_VERSION`), so those events never arrive, and
  libwayland 1.18 has no fields for them.
- `src/linux/shared/input_helper.c`, `src/linux/xrecord/input_helper.c`: define
  `_GNU_SOURCE` before the headers so `vasprintf` has its prototype.

The demo and test trees are not copied; Filee only builds the shared libraries
(`BUILD_DEMO=OFF`, `BUILD_TEST=OFF`).

## Building

From the repository root:

```sh
./build/build-libuiohook.sh
```

`build/build-libuiohook.sh` builds into
`build/.cache/libuiohook/linux-x64/` (or `linux-arm64`) and verifies the result
with `build/check-elf-glibc.py` (default limit: `2.31`). It is invoked by
`build/build-linux.sh`, and the release workflow builds it inside Ubuntu 20.04
for the GitHub-hosted runner.

Build dependencies on Debian/Ubuntu/Kylin/UOS/Deepin:

```sh
sudo apt-get install build-essential cmake pkg-config \
  libx11-dev libxtst-dev libxt-dev libxrandr-dev libx11-xcb-dev \
  libxkbcommon-dev libxkbcommon-x11-dev libinput-dev libudev-dev \
  libwayland-dev wayland-protocols
```

Fedora/openEuler:

```sh
sudo dnf install gcc gcc-c++ make cmake pkgconf-pkg-config \
  libX11-devel libXtst-devel libXt-devel libXrandr-devel libX11-xcb-devel \
  libxkbcommon-devel libxkbcommon-x11-devel libinput-devel libudev-devel \
  wayland-devel wayland-protocols-devel
```

The libraries are distributed under the GNU LGPL-3.0; see `COPYING.md` and
`COPYING.LESSER.md` in this directory.
