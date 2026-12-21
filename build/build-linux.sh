#!/usr/bin/env bash
# One-command Linux build for Filee:
#   environment check and install -> libuiohook for glibc 2.31 -> Filee portable build
#   -> .deb, .rpm, .tar.gz, .AppImage in dist/.
#
# The app is built with the official build/build-portable.ps1, so fonts, bundled
# engines, the install scripts and the portable marker stay the same. The
# libuiohook from SharpHook's NuGet package requires glibc 2.34; this script
# builds Filee's patched copy from source on the target glibc (or accepts a build
# made in an older container with --uiohook-dir) and injects it into the publish
# output before packaging.
set -euo pipefail

repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"

# On some Kylin/UOS networks GitHub downloads over IPv6 stall while IPv4 works
# (PowerShell's Invoke-WebRequest has no short timeout). Use IPv4 for the .NET
# HTTP stack unless the caller explicitly sets DOTNET_SYSTEM_NET_DISABLEIPV6.
if [ -z "${DOTNET_SYSTEM_NET_DISABLEIPV6+x}" ]; then
    export DOTNET_SYSTEM_NET_DISABLEIPV6=1
fi
version_override=""
formats="tar,deb,rpm,appimage"
output="$repo/dist"
uiohook_dir=""
appimage_tool=""
glibc_max="2.31"
skip_install=0
skip_fonts=0
keep_work=0
jobs=""
maintainer=""
homepage=""

usage() {
    cat <<'EOF'
Usage: build/build-linux.sh [options]

Builds Filee for the current Linux architecture and writes packages to dist/.

Options:
      --version VERSION      Package version (default: <Version> in Directory.Build.props)
      --formats LIST         Comma-separated: tar,deb,rpm,appimage (default: all four)
      --output DIR           Output directory (default: dist/)
      --uiohook-dir DIR      Use compatible libuiohook libraries already built in DIR
      --glibc-max VERSION    Target for the libuiohook build (default: 2.31)
      --appimage-tool PATH   Use this appimagetool instead of downloading it
      --skip-install         Do not install missing system packages, .NET SDK or PowerShell
      --skip-fonts           Do not run the font download (or reuse existing fonts)
      --jobs N               Parallel libuiohook build jobs (default: nproc)
      --keep-work            Keep the temporary build directory
      --maintainer TEXT      Maintainer for .deb/.rpm (default from build/package-linux.py)
      --homepage URL         Homepage for .deb/.rpm
  -h, --help                 Show this help

System packages are installed with apt-get, dnf, yum or pacman when they are
missing. A missing .NET 10 SDK is installed from Microsoft's dotnet-install
script into ~/.dotnet; a missing PowerShell 7 is installed from its GitHub
release into ~/.local/share/filee-build. Nothing is installed with --skip-install.

The libuiohook build requires the current host glibc to be no newer than
--glibc-max. On a newer host, build libuiohook in an Ubuntu 20.04 container
(or Kylin V10 SP1) and pass its directory with --uiohook-dir; the GitHub
release workflow does that. The rest of the package still carries the upstream
optional engines (for example rhwp), which can require a newer glibc; see the
notes in build/package-linux.py.
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

info() {
    printf '\n== %s ==\n' "$*"
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --version) [ "$#" -ge 2 ] || die "--version needs a value"; version_override="$2"; shift 2 ;;
        --formats) [ "$#" -ge 2 ] || die "--formats needs a value"; formats="$2"; shift 2 ;;
        --output) [ "$#" -ge 2 ] || die "--output needs a directory"; output="$2"; shift 2 ;;
        --uiohook-dir) [ "$#" -ge 2 ] || die "--uiohook-dir needs a directory"; uiohook_dir="$2"; shift 2 ;;
        --glibc-max) [ "$#" -ge 2 ] || die "--glibc-max needs a version"; glibc_max="$2"; shift 2 ;;
        --appimage-tool) [ "$#" -ge 2 ] || die "--appimage-tool needs a path"; appimage_tool="$2"; shift 2 ;;
        --skip-install|--no-install) skip_install=1; shift ;;
        --skip-fonts) skip_fonts=1; shift ;;
        --jobs) [ "$#" -ge 2 ] || die "--jobs needs a number"; jobs="$2"; shift 2 ;;
        --keep-work) keep_work=1; shift ;;
        --maintainer) [ "$#" -ge 2 ] || die "--maintainer needs a value"; maintainer="$2"; shift 2 ;;
        --homepage) [ "$#" -ge 2 ] || die "--homepage needs a URL"; homepage="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (try --help)" ;;
    esac
done

[ "$(uname -s)" = "Linux" ] || die "this script builds Linux packages on Linux."
case "$(uname -m)" in
    x86_64|amd64) rid="linux-x64"; pwsh_arch="x64" ;;
    aarch64|arm64) rid="linux-arm64"; pwsh_arch="arm64" ;;
    *) die "unsupported architecture: $(uname -m)" ;;
esac
formats="$(printf '%s' "$formats" | tr '[:upper:]' '[:lower:]' | tr -d ' ')"
if [ "$formats" = "all" ]; then
    formats="tar,deb,rpm,appimage"
fi
IFS=',' read -r -a format_list <<< "$formats"
for format in "${format_list[@]}"; do
    case "$format" in
        tar|deb|rpm|appimage) ;;
        *) die "unknown format: $format" ;;
    esac
done
has_format() {
    local wanted="$1"
    local format
    for format in "${format_list[@]}"; do
        [ "$format" = "$wanted" ] && return 0
    done
    return 1
}

if [ -n "$version_override" ]; then
    version="$version_override"
else
    version="$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' "$repo/Directory.Build.props" | head -n 1 | tr -d '\r')"
fi
version="${version#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z][0-9A-Za-z.-]*)?$ ]] || die "invalid version: $version"
mkdir -p "$output"
output="$(cd -- "$output" && pwd -P)"

distro="$(. /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-Linux}")"
host_glibc="$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{print $2}' || true)"
[ -n "$host_glibc" ] || host_glibc="unknown"

info "Environment"
printf 'OS:        %s\n' "$distro"
printf 'Machine:   %s (%s)\n' "$(uname -m)" "$rid"
printf 'glibc:     %s (libuiohook target: %s)\n' "$host_glibc" "$glibc_max"
printf 'Formats:   %s\n' "$formats"
printf 'Output:    %s\n' "$output"

package_manager=""
if command -v apt-get >/dev/null 2>&1; then
    package_manager="apt"
elif command -v dnf >/dev/null 2>&1; then
    package_manager="dnf"
elif command -v yum >/dev/null 2>&1; then
    package_manager="yum"
elif command -v pacman >/dev/null 2>&1; then
    package_manager="pacman"
fi

case "$package_manager" in
    apt)
        base_packages=(ca-certificates curl python3 tar gzip xz-utils)
        uiohook_packages=(build-essential cmake pkg-config libx11-dev libxtst-dev libxt-dev libxrandr-dev \
            libx11-xcb-dev libxkbcommon-dev libxkbcommon-x11-dev libinput-dev libudev-dev libwayland-dev wayland-protocols)
        deb_packages=(dpkg-dev)
        rpm_packages=(rpm)
        appimage_packages=(desktop-file-utils)
        ;;
    dnf|yum)
        base_packages=(ca-certificates curl python3 tar gzip xz)
        uiohook_packages=(gcc gcc-c++ make cmake pkgconf-pkg-config libX11-devel libXtst-devel libXt-devel \
            libXrandr-devel libX11-xcb-devel libxkbcommon-devel libxkbcommon-x11-devel libinput-devel \
            libudev-devel wayland-devel wayland-protocols-devel)
        deb_packages=(dpkg)
        rpm_packages=(rpm-build)
        appimage_packages=(desktop-file-utils)
        ;;
    pacman)
        base_packages=(ca-certificates curl python tar gzip xz)
        uiohook_packages=(base-devel cmake pkgconf libx11 libxtst libxt libxrandr libx11-xcb libxkbcommon \
            libxkbcommon-x11 libinput libudev wayland wayland-protocols)
        deb_packages=(dpkg)
        rpm_packages=(rpm-tools)
        appimage_packages=(desktop-file-utils)
        ;;
    *)
        base_packages=()
        uiohook_packages=()
        deb_packages=()
        rpm_packages=()
        appimage_packages=()
        ;;
esac

apt_updated=0
run_privileged() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    elif command -v sudo >/dev/null 2>&1; then
        sudo "$@"
    else
        die "installing packages needs root or sudo; install the missing packages manually or pass --skip-install"
    fi
}

install_packages() {
    local reason="$1"
    shift
    [ "$#" -gt 0 ] || return 0
    if [ "$skip_install" -eq 1 ]; then
        echo "Missing $reason:" >&2
        printf '  %s\n' "$@" >&2
        die "install these packages or rerun without --skip-install"
    fi
    [ -n "$package_manager" ] || die "no supported package manager found (need apt-get, dnf, yum or pacman); install $* manually"
    case "$package_manager" in
        apt)
            if [ "$apt_updated" -eq 0 ]; then
                info "Updating apt package lists"
                run_privileged env DEBIAN_FRONTEND=noninteractive apt-get update
                apt_updated=1
            fi
            info "Installing missing $reason"
            run_privileged env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@"
            ;;
        dnf)
            info "Installing missing $reason"
            run_privileged dnf install -y "$@"
            ;;
        yum)
            info "Installing missing $reason"
            run_privileged yum install -y "$@"
            ;;
        pacman)
            info "Installing missing $reason"
            run_privileged pacman -S --needed --noconfirm "$@"
            ;;
    esac
}

base_missing=0
for command_name in curl python3 tar gzip xz; do
    command -v "$command_name" >/dev/null 2>&1 || base_missing=1
done
[ -f /etc/ssl/certs/ca-certificates.crt ] || base_missing=1
if [ "$base_missing" -eq 1 ]; then
    install_packages "base build tools" "${base_packages[@]}"
fi

# .NET 10 SDK (the repository's global.json asks for 10.0.100, latestFeature).
DOTNET_BIN=""
find_dotnet() {
    local candidate
    local candidates=()
    if command -v dotnet >/dev/null 2>&1; then
        candidates+=("$(command -v dotnet)")
    fi
    candidates+=("$HOME/.dotnet/dotnet" "/usr/share/dotnet/dotnet" "/usr/lib/dotnet/dotnet")
    for candidate in "${candidates[@]}"; do
        [ -x "$candidate" ] || continue
        if "$candidate" --list-sdks 2>/dev/null | grep -qE '^10\.'; then
            DOTNET_BIN="$candidate"
            return 0
        fi
    done
    return 1
}

if ! find_dotnet; then
    [ "$skip_install" -eq 0 ] || die ".NET SDK 10 is missing (install it or rerun without --skip-install)"
    info "Installing .NET SDK 10 into $HOME/.dotnet"
    installer="$repo/build/.cache/tools/dotnet-install.sh"
    mkdir -p "$(dirname "$installer")"
    if [ ! -s "$installer" ]; then
        curl -fsSL --retry 5 --retry-delay 3 -o "$installer" https://dot.net/v1/dotnet-install.sh
    fi
    bash "$installer" --channel 10.0 --quality ga --install-dir "$HOME/.dotnet" --no-path
    find_dotnet || die ".NET SDK 10 installation did not produce a usable dotnet"
fi
export DOTNET_ROOT="$(dirname "$(readlink -f "$DOTNET_BIN" || printf '%s' "$DOTNET_BIN")")"
export PATH="$DOTNET_ROOT:$PATH"
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1
echo "dotnet:    $("$DOTNET_BIN" --version | head -n 1) ($DOTNET_BIN)"

# PowerShell 7, needed by the official PowerShell build scripts.
POWERSHELL_VERSION="7.4.6"
POWERSHELL_SHA256_X64="6f6015203c47806c5cc444c19d8ed019695e610fbd948154264bf9ca8e157561"
POWERSHELL_SHA256_ARM64="c0159b03e85f44ae1e7697818a011558da6c813d0aae848bf5ac13bf435d8624"
PWSH_BIN=""
find_pwsh() {
    local candidate
    local candidates=()
    if command -v pwsh >/dev/null 2>&1; then
        candidates+=("$(command -v pwsh)")
    fi
    candidates+=(
        "/opt/microsoft/powershell/7/pwsh"
        "$HOME/.local/share/powershell/pwsh"
        "$HOME/.local/share/filee-build/powershell-$POWERSHELL_VERSION/pwsh"
        "$HOME/.local/bin/pwsh"
    )
    for candidate in "${candidates[@]}"; do
        [ -x "$candidate" ] || continue
        local major
        major="$("$candidate" -NoProfile -Command '$PSVersionTable.PSVersion.Major' 2>/dev/null | tr -d '\r')" || continue
        if [ -n "$major" ] && [ "$major" -ge 7 ] 2>/dev/null; then
            PWSH_BIN="$candidate"
            return 0
        fi
    done
    return 1
}

if ! find_pwsh; then
    [ "$skip_install" -eq 0 ] || die "PowerShell 7 is missing (install it or rerun without --skip-install)"
    case "$pwsh_arch" in
        x64) powershell_sha256="$POWERSHELL_SHA256_X64" ;;
        arm64) powershell_sha256="$POWERSHELL_SHA256_ARM64" ;;
        *) die "no pinned PowerShell 7.4.6 SHA-256 for $pwsh_arch" ;;
    esac
    info "Installing PowerShell $POWERSHELL_VERSION into $HOME/.local/share/filee-build"
    archive="$repo/build/.cache/tools/powershell-$POWERSHELL_VERSION-linux-$pwsh_arch.tar.gz"
    mkdir -p "$(dirname "$archive")"
    if [ ! -s "$archive" ]; then
        curl -fsSL --retry 5 --retry-delay 3 -o "$archive.partial" \
            "https://github.com/PowerShell/PowerShell/releases/download/v$POWERSHELL_VERSION/powershell-$POWERSHELL_VERSION-linux-$pwsh_arch.tar.gz"
        mv "$archive.partial" "$archive"
    fi
    actual="$(sha256sum "$archive" | awk '{print $1}')"
    [ "$actual" = "$powershell_sha256" ] || die "PowerShell archive checksum mismatch (expected $powershell_sha256, got $actual)"
    pwsh_dir="$HOME/.local/share/filee-build/powershell-$POWERSHELL_VERSION"
    mkdir -p "$HOME/.local/share/filee-build"
    staging="$(mktemp -d "$HOME/.local/share/filee-build/.pwsh.XXXXXX")"
    tar -xzf "$archive" -C "$staging"
    [ -x "$staging/pwsh" ] || { rm -rf "$staging"; die "the PowerShell archive has no pwsh executable"; }
    mkdir -p "$(dirname "$pwsh_dir")"
    rm -rf "$pwsh_dir"
    mv "$staging" "$pwsh_dir"
    find_pwsh || die "PowerShell installation did not produce a usable pwsh"
fi
export PATH="$(dirname "$PWSH_BIN"):$PATH"
export POWERSHELL_TELEMETRY_OPTOUT=1
echo "pwsh:      $("$PWSH_BIN" -NoProfile -Command '$PSVersionTable.PSVersion.ToString()') (${PWSH_BIN})"

# libuiohook: use the supplied directory or build the compatibility version natively.
if [ -n "$uiohook_dir" ]; then
    uiohook_dir="$(cd -- "$uiohook_dir" && pwd -P)" || die "cannot access --uiohook-dir"
    for library in libuiohook.so libuiohook-x11.so libuiohook-xrecord.so libuiohook-wayland.so; do
        [ -f "$uiohook_dir/$library" ] || die "--uiohook-dir has no $library: $uiohook_dir"
    done
    python3 "$repo/build/check-elf-glibc.py" --max "$glibc_max" "$uiohook_dir"
    echo "uiohook:   using $uiohook_dir"
else
    if [ "$host_glibc" != "unknown" ] && [ "$(printf '%s\n%s\n' "$host_glibc" "$glibc_max" | sort -V | tail -n 1)" != "$glibc_max" ]; then
        die "host glibc $host_glibc is newer than the target $glibc_max; build libuiohook in an Ubuntu 20.04 container (or Kylin V10 SP1) and pass --uiohook-dir, or raise --glibc-max"
    fi
    uiohook_missing=0
    for command_name in cmake cc make pkg-config wayland-scanner; do
        command -v "$command_name" >/dev/null 2>&1 || uiohook_missing=1
    done
    for module in libinput libudev x11 xtst xt xrandr xkbcommon xkbcommon-x11 x11-xcb wayland-client wayland-protocols; do
        pkg-config --exists "$module" 2>/dev/null || uiohook_missing=1
    done
    if [ "$uiohook_missing" -eq 1 ]; then
        install_packages "libuiohook build dependencies" "${uiohook_packages[@]}"
    fi
    uiohook_args=(--glibc-max "$glibc_max")
    [ -n "$jobs" ] && uiohook_args+=(--jobs "$jobs")
    bash "$repo/build/build-libuiohook.sh" "${uiohook_args[@]}"
    uiohook_dir="$repo/build/.cache/libuiohook/$rid"
    echo "uiohook:   built $uiohook_dir"
fi

# Packaging tools for the requested formats.
if has_format deb && ! command -v dpkg-deb >/dev/null 2>&1; then
    install_packages "Debian package tools" "${deb_packages[@]}"
fi
if has_format rpm && ! command -v rpmbuild >/dev/null 2>&1; then
    install_packages "RPM package tools" "${rpm_packages[@]}"
fi
if has_format appimage && ! command -v desktop-file-validate >/dev/null 2>&1; then
    install_packages "AppImage desktop-file tools" "${appimage_packages[@]}"
fi

mkdir -p "$repo/build/.cache"
work="$(mktemp -d "$repo/build/.cache/linux-build.XXXXXX")"
cleanup() {
    if [ "$keep_work" -eq 1 ]; then
        echo "Work directory kept: $work"
    else
        rm -rf "$work"
    fi
}
trap cleanup EXIT

info "Prefetching bundled engines for $rid"
python3 "$repo/build/prefetch-portable-engines.py" --rid "$rid"

mkdir -p "$work/portable"
info "Building Filee $version ($rid)"
portable_args=(
    -NoProfile -NonInteractive -File "$repo/build/build-portable.ps1"
    -Runtime "$rid" -Version "$version" -OutputDir "$work/portable"
    -UiohookOverride "$uiohook_dir"
)
[ "$skip_fonts" -eq 1 ] && portable_args+=(-SkipFonts)
"$PWSH_BIN" "${portable_args[@]}"

tar_file="$work/portable/Filee-$version-$rid.tar.gz"
[ -f "$tar_file" ] || die "build-portable.ps1 did not produce $tar_file"

info "Packaging"
package_args=(
    --portable-tar "$tar_file" --version "$version" --rid "$rid"
    --formats "$formats" --output "$output"
)
[ -n "$maintainer" ] && package_args+=(--maintainer "$maintainer")
[ -n "$homepage" ] && package_args+=(--homepage "$homepage")
[ -n "$appimage_tool" ] && package_args+=(--appimage-tool "$appimage_tool")
python3 "$repo/build/package-linux.py" "${package_args[@]}"

info "Done"
for path in "$output"/Filee-"$version"-"$rid".* "$output"/Filee-"$version"-$rid-SHA256SUMS.txt; do
    [ -f "$path" ] && printf '%s\n' "$path"
done
