#!/usr/bin/env bash
# Builds Filee's modified libuiohook (tag 2.0.3) from build/libuiohook, for the
# machine it runs on. The result is what build/build-portable.ps1 injects into
# SharpHook's publish output so Linux packages do not need to replace DLLs after
# installation.
set -euo pipefail

repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
source_dir="$repo/build/libuiohook"
glibc_max="2.31"
jobs="${UIOHOOK_JOBS:-}"
output=""
clean=0

usage() {
    cat <<'EOF'
Usage: build/build-libuiohook.sh [options]

Builds the patched libuiohook sources for the current Linux architecture.

Options:
  -o, --output DIR      Output directory (default: build/.cache/libuiohook/linux-<arch>)
      --glibc-max VER   Max GLIBC symbol version allowed in the result (default: 2.31)
  -j, --jobs N          Parallel build jobs (default: nproc)
      --clean           Remove the incremental CMake build directory first
  -h, --help            Show this help

The build host's glibc must be no newer than --glibc-max: a native compiler cannot
produce libraries for an older glibc. For a newer host, build this inside Ubuntu
20.04 (or pass the outputs of such a build to build/build-linux.sh via --uiohook-dir).
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        -o|--output) [ "$#" -ge 2 ] || { echo "--output needs a directory" >&2; exit 2; }; output="$2"; shift 2 ;;
        --glibc-max) [ "$#" -ge 2 ] || { echo "--glibc-max needs a version" >&2; exit 2; }; glibc_max="$2"; shift 2 ;;
        -j|--jobs) [ "$#" -ge 2 ] || { echo "--jobs needs a number" >&2; exit 2; }; jobs="$2"; shift 2 ;;
        --clean) clean=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

case "$(uname -m)" in
    x86_64|amd64) rid="linux-x64" ;;
    aarch64|arm64) rid="linux-arm64" ;;
    *) echo "Unsupported architecture: $(uname -m). Only x64 and arm64 Linux are supported." >&2; exit 1 ;;
esac
if [ -z "$jobs" ]; then
    jobs="$(nproc 2>/dev/null || echo 2)"
fi
[ -d "$source_dir" ] || { echo "Missing libuiohook source: $source_dir" >&2; exit 1; }
if [ -z "$output" ]; then
    output="$repo/build/.cache/libuiohook/$rid"
fi
mkdir -p "$output"
output="$(cd -- "$output" && pwd -P)"

host_glibc="$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{print $2}' || true)"
if [ -n "$host_glibc" ] && [ "$(printf '%s\n%s\n' "$host_glibc" "$glibc_max" | sort -V | tail -n 1)" != "$glibc_max" ]; then
    echo "This host has glibc $host_glibc; a native build cannot target glibc $glibc_max." >&2
    echo "Build inside Ubuntu 20.04/Kylin V10 SP1, or pass a --glibc-max for this host." >&2
    exit 1
fi

missing=""
for cmd in cmake cc make pkg-config python3 wayland-scanner; do
    command -v "$cmd" >/dev/null 2>&1 || missing="$missing $cmd"
done
modules="libinput libudev x11 xtst xt xrandr xkbcommon xkbcommon-x11 x11-xcb wayland-client wayland-protocols"
for module in $modules; do
    pkg-config --exists "$module" 2>/dev/null || missing="$missing $module"
done
if [ -n "$missing" ]; then
    echo "Missing libuiohook build dependencies:$missing" >&2
    cat >&2 <<'EOF'
Debian/Ubuntu/Kylin/UOS/Deepin:
  sudo apt-get install build-essential cmake pkg-config libx11-dev libxtst-dev libxt-dev \
    libxrandr-dev libx11-xcb-dev libxkbcommon-dev libxkbcommon-x11-dev libinput-dev \
    libudev-dev libwayland-dev wayland-protocols
Fedora/openEuler:
  sudo dnf install gcc gcc-c++ make cmake pkgconf-pkg-config libX11-devel libXtst-devel \
    libXt-devel libXrandr-devel libX11-xcb-devel libxkbcommon-devel libxkbcommon-x11-devel \
    libinput-devel libudev-devel wayland-devel wayland-protocols-devel
EOF
    exit 1
fi

build_dir="$repo/build/.cache/libuiohook-build/$rid"
if [ "$clean" -eq 1 ]; then
    rm -rf "$build_dir"
fi
stage="$(mktemp -d "${TMPDIR:-/tmp}/filee-uiohook-stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

cmake -S "$source_dir" -B "$build_dir" -G "Unix Makefiles" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$stage/install" \
    -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_C_FLAGS="-std=gnu17" \
    -DBUILD_DEMO=OFF \
    -DBUILD_TEST=OFF
cmake --build "$build_dir" --parallel "$jobs"
cmake --install "$build_dir"

expected="libuiohook.so libuiohook-x11.so libuiohook-xrecord.so libuiohook-wayland.so"
for name in $expected; do
    [ -f "$stage/install/lib/$name" ] || { echo "libuiohook build did not produce $name" >&2; exit 1; }
    install -m 0755 "$stage/install/lib/$name" "$output/$name"
done

{
    echo "Filee libuiohook compatibility build"
    echo "Source: build/libuiohook (TolikPylypchuk/libuiohook tag 2.0.3, commit 9e1f4bdd40c841017321849c2cb06d9b23dd8d1c)"
    echo "RID: $rid"
    echo "Host: $(uname -srm)"
    echo "Compiler: $(cc --version | head -n 1)"
    echo "CMake: $(cmake --version | head -n 1)"
    echo "Max GLIBC symbol version: $glibc_max"
    echo "Built: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$output/BUILD-INFO.txt"

python3 "$repo/build/check-elf-glibc.py" --max "$glibc_max" "$output"
echo "libuiohook written to: $output"
