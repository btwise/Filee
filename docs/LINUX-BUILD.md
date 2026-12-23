# Linux builds and packages

This fork adds a Linux build script and manual platform release workflows on top
of the upstream build:

- `build/build-linux.sh` — a local one-command build that checks/install tools,
  builds Filee's compatibility `libuiohook` for glibc 2.31, runs the official
  `build-portable.ps1`, and packages `.deb`, `.rpm`, `.tar.gz` and `.AppImage`
  files into `dist/`.
- `.github/workflows/release-linux.yml` — a GitHub Actions builder for the same
  Linux packages. It uploads them as workflow artifacts and does not publish a
  release; run it manually or let the multi-platform `release-all.yml` call it.

## One-command local build

On the Linux machine:

```sh
./build/build-linux.sh
```

It tests the environment first:

- detects the distribution, architecture and glibc version;
- locates `dotnet` (10.x SDK) and `pwsh` (7.x), installing them under the user's
  home if missing and allowed (`.NET` from `dot.net/v1/dotnet-install.sh`,
  PowerShell 7.4.6 from GitHub);
- installs missing system packages with `apt-get`, `dnf`, `yum` or `pacman`
  when running as root or when `sudo` is available;
- builds the compatibility `libuiohook` (unless `--uiohook-dir` is passed);
- reuses or prefetches the bundled rhwp and 7-Zip engine archives with curl
  (`build/prefetch-portable-engines.py`), because PowerShell's larger GitHub
  downloads can time out on affected networks;
- runs `build/build-portable.ps1` (which downloads fonts, unpacks the engines
  and produces the portable tar.gz);
- calls `build/package-linux.py` to build the other formats.

On Kylin/UOS networks where GitHub over IPv6 stalls, the script sets
`DOTNET_SYSTEM_NET_DISABLEIPV6=1` for the .NET/PowerShell downloads by default;
export it as `0` to keep IPv6.

The default result in `dist/` is:

```text
Filee-2.7.0-linux-x64.tar.gz
Filee-2.7.0-linux-x64.deb
Filee-2.7.0-linux-x64.rpm
Filee-2.7.0-linux-x64.AppImage
Filee-2.7.0-linux-x64-SHA256SUMS.txt
```

The script does not run the .NET test suite; run `dotnet test Filee.slnx -c Release`
separately. The portable tar.gz keeps the upstream `install.sh`/`uninstall.sh`
workflow.

The same script runs on an arm64 host and builds `linux-arm64` packages. The
PowerShell, appimagetool and engine downloads have pinned arm64 checksums too.
`release-linux.yml` builds both `linux-x64` and `linux-arm64`.

### Options

| Option | Meaning |
|---|---|
| `--version VERSION` | Version to build; default is `<Version>` from `Directory.Build.props`. |
| `--formats LIST` | Comma-separated subset of `tar,deb,rpm,appimage` (default all). |
| `--output DIR` | Output directory; default `dist/`. |
| `--uiohook-dir DIR` | Use already-built compatible `libuiohook` libraries instead of compiling them. |
| `--glibc-max VERSION` | Maximum GLIBC symbol version accepted from the libuiohook build (default `2.31`). |
| `--appimage-tool PATH` | Use a supplied `appimagetool` instead of downloading the pinned 1.9.0 tool. |
| `--skip-install` | Do not install missing system packages, .NET SDK or PowerShell. |
| `--skip-fonts` | Reuse existing fonts / skip the font download. |
| `--jobs N` | Parallelism for the libuiohook C build. |
| `--keep-work` | Keep the temporary staging directory. |
| `--maintainer TEXT` | Maintainer in `.deb` and `.rpm` metadata. |
| `--homepage URL` | Homepage in `.deb` and `.rpm` metadata. |

### Installing the packages

The system packages install the app under `/opt/filee`, the CLI symlink
`/usr/bin/filee`, the desktop entry
`/usr/share/applications/com.filee.app.desktop`, the icon and license notices:

```sh
sudo apt install ./Filee-2.7.0-linux-x64.deb
sudo dnf install ./Filee-2.7.0-linux-x64.rpm
chmod +x Filee-2.7.0-linux-x64.AppImage
./Filee-2.7.0-linux-x64.AppImage
```

The packages deliberately do not include the `filee.portable` marker and do not
install into the per-user layout that `install.sh` manages. Settings still live
under `~/.config/Filee`; downloaded engines still go to the normal user engine
directory. The AppImage carries the app and bundled engines in its own mount.

## libuiohook and the glibc 2.31 target

SharpHook 8.0.3's NuGet package contains `libuiohook` libraries that require
GLIBC_2.34. Kylin V10 SP1 has glibc 2.31, so gestures would fail to start there
until the libraries were replaced by hand.

This fork now builds its own copy from
[`build/libuiohook`](../build/libuiohook) (the SharpHook fork of libuiohook tag
2.0.3 plus compatibility patches; see
[`build/libuiohook/README-FILEE.md`](../build/libuiohook/README-FILEE.md)). Four
libraries are produced and injected into both `Filee.App` and `Filee.Cli`
publish outputs, including `libuiohook-wayland.so`:

- `libuiohook.so`
- `libuiohook-x11.so`
- `libuiohook-xrecord.so`
- `libuiohook-wayland.so`

On Kylin V10 SP1 the result needs no symbol newer than `GLIBC_2.8`. Building on
a newer host cannot lower the requirement further than that host's glibc; build
inside Ubuntu 20.04 (or Kylin V10 SP1) and pass the result as `--uiohook-dir`, as
the GitHub workflow does. A normal host build uses `--glibc-max 2.31` and refuses
to claim a lower target than its own glibc.

These numbers are **minimum requirements, not a maximum or an exclusive runtime
target**. GLIBC symbol versions are backward-compatible: a library that needs only
`GLIBC_2.8` runs on glibc 2.31, 2.35, 2.39 and newer versions too. The 2.31 check
is therefore a build-time floor that keeps the produced files compatible with
Kylin V10 SP1; it does not prevent installing the same package on an officially
supported newer Ubuntu. The workflow builds the libraries on Ubuntu 20.04 and
packages them on Ubuntu 24.04 for exactly this reason.

The compatibility build uses the legacy `LIBINPUT_EVENT_POINTER_AXIS` stream for
wheel events. libinput 1.19 and newer still generate that event stream separately
from the high-resolution scroll stream (the project warns callers not to mix the
two, and this build only consumes the legacy one), so it continues to receive
wheel events on newer systems. Quick-drag gestures do not depend on wheel events.
If exact high-resolution wheel parity is wanted later, the source can be changed
to select the new libinput API when built against libinput 1.19 or newer.

`build/build-portable.ps1` accepts `-UiohookOverride <dir>` and passes it to the
MSBuild target in `Directory.Build.targets`. Without an override it looks in
`build/.cache/libuiohook/<runtime>`; if that is absent it falls back to SharpHook's
NuGet libraries and prints a warning. The one-command build and the release
workflow always provide the compatibility build.

### Scope of the glibc lowering

The gesture stack (`libuiohook`) and the main application run with glibc 2.31.
Other bundled native pieces still come from upstream and can keep newer
requirements: in particular the `rhwp` engine and the Unhwp library from NuGet
need glibc 2.34/2.35 unless they are rebuilt too. A run of

```sh
python3 build/check-elf-glibc.py --max 2.31 <unpacked package>
```

will therefore still report those engine files. The build script only checks the
four libuiohook libraries for 2.31. Lowering the remaining engines is a separate
change from this one, which exists so that Filee's quick drag gestures work on
the domestic systems' older glibc.

## GitHub Actions release workflows

The fork's active release workflows are four manually started workflows. Upstream
workflow files are also kept in `.github/workflows` so upstream updates merge
cleanly, but they must be disabled in GitHub Actions; only these four should be
enabled. The four active workflows have no push, pull-request, tag or schedule
trigger:

- `release-linux.yml` — Linux x64/arm64 tar.gz, .deb, .rpm and .AppImage.
- `release-macos.yml` — macOS x64/arm64 DMG only; the tar.gz is skipped. Both
  DMGs are built back-to-back in one Intel job, so the workflow needs only one
  macOS runner and never leaves a second architecture queued for capacity.
- `release-Windows.yml` — Windows x64/arm64 Setup .exe and Portable .zip.
- `release-all.yml` — the multi-platform entry point (display name `Release All`).
  It is named to avoid colliding with upstream's `release.yml`; it calls the
  three platform builders and publishes their packages as one GitHub Release.

The upstream `release.yml`, CI, build, packaging, issue-labeling and native-helper
workflows are reference files in this fork and must remain disabled in GitHub
Actions. Disabling is a repository setting, not a file change; review the Actions
tab after merging upstream changes because newly added upstream workflows start
enabled.

Each platform workflow can be run by itself from the Actions page. It uploads
workflow artifacts and does not create a Release; each also accepts an optional
`version` input. `release-all.yml` is the only publisher.

`release-all.yml` has optional inputs:

- `version`: empty uses `<Version>` from `Directory.Build.props`.
- `release_tag`: empty generates `v<version>-build.<run_number>`.

Our four release workflows have no push, tag or pull-request trigger: start the
release manually with Actions > **Release All**. The publishing job checks that
`main` still points at the workflow's commit. If a push moved main during the
build, it fails instead of creating a release for a stale commit; run it again
from the new main.

`release-linux.yml`:

1. `libuiohook` job: builds the compatibility libraries inside an Ubuntu 20.04
   Docker container (glibc 2.31), using
   [`build/build-libuiohook.sh`](../build/build-libuiohook.sh), on x64 and arm64
   runners.
2. `package` job: downloads the matching libraries, runs
   `build/build-linux.sh --uiohook-dir ... --version ...`, and uploads each
   architecture's Linux packages. Tests are not run.

The platform packages are self-use builds. Linux packages have the glibc 2.31
libuiohook, but optional bundled engines such as rhwp keep their upstream glibc
requirements. Windows Setup.exe/Portable.zip are unsigned, and macOS DMGs are
ad-hoc signed and not notarized.

The `linux-arm64` package does not include the Unhwp library: upstream's Unhwp
NuGet package has no arm64 binary, so HWP/HWPX to text, Markdown and HTML is not
available in that artifact. The bundled rhwp and 7-Zip engines are still
included (subject to their own glibc requirements).

The built app still embeds the upstream `FileeRepositoryUrl` and update public
key from `Directory.Build.props`; the fork's releases are therefore not a
self-update channel by default. Configure a fork repository URL and update-signing
key separately if the built-in updater should follow this fork, or update through
the package manager / GitHub Releases.
