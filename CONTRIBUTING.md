# Contributing to Filee

Thanks for helping! Filee is built to be easy to extend: most contributions touch one file plus a test.

## Setup

1. Install the .NET 10 SDK (the exact feature band is pinned in `global.json`, newer patches roll forward).
2. `pwsh build/fetch-fonts.ps1` (optional, for the Noto Sans UI fonts).
3. `pwsh build/fetch-engines.ps1 -Only rhwp,pandoc` (optional: rhwp renders HWP/HWPX, and everything converted
   through HWPX — DOCX, XLSX, CSV, PPTX, Markdown — to PDF, and converts HWP ↔ HWPX; Pandoc adds HTML / Markdown ↔
   DOCX. XLSX ↔ CSV and anything → HWPX work without either). Without `-Only` it also downloads LibreOffice with
   H2Orestart and Java (~420 MB), which only older formats such as DOC, XLS and PPT need. Engines in the
   repository's `engines/` folder are picked up by debug builds; users download the large ones from the app.
   Filee can also discover supported engines on `PATH` and in their standard installation folders. Settings >
   Engines lets you choose a specific copy. Microsoft Office is not used.
4. `dotnet run --project src/Filee.App`, `dotnet test`.

To try a build next to the Filee you use every day (testing, measuring memory), set `FILEE_DATA_DIR` to an empty
folder first. Settings, logs and downloaded engines then live there, the copy is its own single instance (later
launches with the same variable, `--quit` included, reach it and never your installed Filee), and it registers no
startup entry, context menu or Explorer menu.

Any IDE works (Visual Studio 2022+, Rider, VS Code with C# Dev Kit).

## Linux and macOS development

Linux packages (x64, ARM64) are released like Windows; macOS stays a preview until it is notarized. Install .NET 10
and PowerShell 7, then build on the target OS. Supported package targets are `linux-x64`, `linux-arm64`, `osx-x64` and `osx-arm64`.

```sh
pwsh build/fetch-fonts.ps1
pwsh build/fetch-portable-engines.ps1 -Runtime linux-x64 -Destination engines
dotnet test Filee.slnx -c Release
pwsh build/build-portable.ps1 -Runtime linux-x64
```

Use the matching runtime on a Mac or ARM64 Linux machine. A Mac also needs dmgbuild for the disk image. Homebrew's
Python refuses `pip install` outside a virtual environment (PEP 668), so install it into one and run the build from
a shell where that environment is active:

```sh
python3 -m venv ~/.venvs/filee-dmg
source ~/.venvs/filee-dmg/bin/activate
python3 -m pip install -r installer/macos/dmg/requirements.txt
```

`build-portable.ps1` checks for it with `python3 -c 'import dmgbuild'`, so a pipx install isn't found.
Magick.NET has no ImageMagick library for Intel Macs: there,
put Filee's own next to each build after building, e.g.
`pwsh build/fetch-magick-native.ps1 -Runtime osx-x64 -Destination src/Filee.App/bin/Debug/net10.0`. Packaging runs on Linux/macOS so archives retain
executable permissions. Each archive contains the app, CLI, rhwp, 7-Zip, installation instructions and per-user
install/uninstall scripts. `Filee-<version>-<rid>-SHA256SUMS.txt` verifies the archive. macOS bundles use
`com.filee.app` and a development ad-hoc signature by default; public distribution still needs Developer ID signing
and notarization. `-SigningIdentity` can supply a signing identity, but does not perform notarization.

This fork's Linux packages are built on Ubuntu 24.04 and must run on Ubuntu 22.04 (glibc 2.35) or newer. The
`release-linux.yml` builder builds `libuiohook` on Ubuntu 20.04 for glibc 2.31 and packages the engines pinned in
`src/Filee.Engines/Infrastructure/engines.json`; optional engines can still need a newer glibc. A local package
without those overrides needs the glibc of the machine that built it. Check a package with
`python3 build/check-elf-glibc.py --max 2.35 <unpacked package>`. See [docs/ENGINES.md](docs/ENGINES.md#linux-builds-for-older-glibc).

For this fork's one-command Linux build, run `./build/build-linux.sh` on the Linux machine. It installs missing
build and packaging tools, locates or installs .NET 10 and PowerShell 7, builds the patched `libuiohook` for glibc
2.31 (Kylin V10 SP1), runs `build-portable.ps1`, and writes `.deb`, `.rpm`, `.tar.gz` and `.AppImage` files plus a
checksum file to `dist/`. The fork-specific `.github/workflows/release-linux.yml` builds `libuiohook` inside Ubuntu
20.04 and passes it to the package build with `--uiohook-dir`; the manual `release-all.yml` calls it. The main app and
the input hook start on glibc 2.31, but bundled optional engines such as rhwp and Unhwp still have their own (newer)
glibc requirements unless they are rebuilt for 2.31 too. See [docs/LINUX-BUILD.md](docs/LINUX-BUILD.md).

- **Linux:** drag gestures require X11 by default. Install the Avalonia desktop dependencies (fontconfig, FreeType, X11,
  Xrandr, Xi, Xtst, Xt, XkbCommon, ICE and SM) and CJK fonts for document comparisons. File actions are installed for
  Thunar, Nautilus, Nemo, Dolphin, Flea (in Flea, unhide "Run script" in its menu settings to show the action) and
  Favnyr (an "Open with" command in its `openers.toml`, next to the user's own; Favnyr reads it when a window opens). The first enabled keyboard shortcut uses Thunar's native custom action;
  close Thunar before changing or pausing that shortcut and reopen it afterwards. Global selected-file queries
  and hold gestures are not supported. Wayland can use file actions, the drop zone, watch folders and CLI.
  On KDE Plasma 6 and Hyprland, the drag gesture can also run there, experimentally with `FILEE_WAYLAND_GESTURES=1`. It needs
  the user in the `input` group (libuiohook's libinput back end) and a compositor positioning mechanism (the KWin script in
  `installer/linux/kwin` or a Hyprland floating window rule). Native Wayland support (`Avalonia.Wayland`) is also available
  as an opt-in via `FILEE_USE_WAYLAND=1`. See `installer/linux/INSTALL.txt`.
  On GNOME Wayland, the bundled Shell extension supplies pointer state through a private Unix socket; no input
  group is required. See [docs/GNOME-WAYLAND.md](docs/GNOME-WAYLAND.md) for setup, limits and troubleshooting.
- **macOS:** grant Filee Accessibility permission for gestures and Finder Automation permission for selection.
  Keep the development `.app` at a stable path while testing these permissions. Finder integration is a Quick
  Action under Services; auto-start uses a per-user LaunchAgent.
- **Engines:** packages are selected by OS and architecture. Linux LibreOffice/Ghostscript and macOS
  FFmpeg/Ghostscript currently use system or user-selected installations. Linux ARM64 has no Unhwp native binary.
  The macOS LibreOffice package does not include H2Orestart; native rhwp/Unhwp provide the supported HWP routes.
  Use Settings > Engines to inspect actual availability before comparing formats.

The platform release workflows build packages without running the test suite; `release-all.yml` calls them and publishes
the result. Before releasing a port's packages, verify the installed package, CLI conversion, Finder/Thunar selection
with Unicode and spaced paths, drag and keyboard gestures, permissions denied/granted, Retina/scaling, tray, login
startup, engine downloads, watch folders, and uninstall.

The website lives in the adjacent `../filee-web` repository. Its downloads must match real release assets and
keep macOS marked as a preview until it is notarized.

## Where things live

Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) first. In short:

- **New file format or engine** → `src/Filee.Engines`, see [docs/ADDING-A-CONVERTER.md](docs/ADDING-A-CONVERTER.md).
  Which formats and tools are shown by default, and which new output formats come in, is in
  [docs/FORMAT-RULES.md](docs/FORMAT-RULES.md).
- **New language** → `src/Filee.App/Assets/i18n`, see [docs/ADDING-A-LANGUAGE.md](docs/ADDING-A-LANGUAGE.md).
- **UI** → `src/Filee.App/Views` (XAML) + `ViewModels` (CommunityToolkit.Mvvm).
- **Domain rules** (routes, output names, settings) → `src/Filee.Core` — no UI or OS code here.

## Code style

- `dotnet format` must pass (for example `dotnet format Filee.slnx --verify-no-changes`). `.editorconfig` has the rules.
- Comments are in English so every contributor can read them.
  - Every file starts with a short comment saying what it is for.
  - Public types and members get `///` XML docs.
  - Explain *why* for anything non-obvious (workarounds, engine quirks) — see `LibreOfficeConverter.cs` for the tone.
- Keep UI strings out of code: add a key to every `i18n/*.json` file (a test checks they match).
- Prefer small, focused pull requests.

## Tests

- `tests/Filee.Core.Tests` – pure logic (fast).
- `tests/Filee.Engines.Tests` – real conversions on generated input files. Tests needing an engine that is not
  installed skip automatically. XLSX and PPTX inputs are generated by `OfficeBuilders.cs`, DOCX by
  `DocxBuilder.cs`.
- `tests/Filee.App.Tests` – gesture state machine, donut geometry, translations and headless UI rendering.
  Screenshots of every page land in `tests/Filee.App.Tests/bin/<config>/net10.0/screenshots` — attach them to
  UI pull requests. A screenshot whose name has a language code (`page-theme-en.png`) is in a folder for that
  language, such as `screenshots/en` or `screenshots/pt-BR`; the others are in `screenshots` itself.

## Pull requests

1. Fork, create a branch, make your change with tests.
2. `dotnet format && dotnet test`.
3. Open a PR and fill in the template. Screenshots for UI changes, please.

Write the PR title and description in English so reviewers and future contributors can follow the change (code comments are in English too). Issues can be in any language: add English too if you can, a machine translation is fine, and we reply in your language.

## Releasing (maintainers)

Bump `<Version>` in `Directory.Build.props`, merge to main, then open Actions > **Release All** and run the workflow
manually. Our four release workflows have no push, tag or pull-request triggers. Upstream workflow files are kept in
`.github/workflows` for clean upstream merges but must be disabled in GitHub Actions. `release-all.yml` resolves the
version and tag (both inputs are optional; an empty tag becomes `v<version>-build.<run number>`), calls the Linux,
macOS and Windows platform builders, and publishes one GitHub Release with x64 and arm64 packages:

- Linux: tar.gz, deb, rpm and AppImage.
- macOS: DMG only, ad-hoc signed and not notarized.
- Windows: Setup.exe and Portable.zip, unsigned.

The platform workflows can also be run on their own from the Actions page; they only upload workflow artifacts. These
self-use builds do not use the upstream signing flow (`build/sign-release.ps1`, `sign-windows.ps1` and the update
key).

### "What's new" slides for a release

A release with features worth showing gets slides, which Filee shows once after updating to it (see
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#whats-new-slides)). A release without slides shows nothing.

1. Write the CHANGELOG section with its `<!-- update -->` lines first: the slides are the visual version of it.
   Pick 5–7 features; put the small ones together on a last "And more" slide.
2. Edit `src/Filee.App/Assets/WhatsNew/latest/slides.json`: set its `version`, and per slide an `id`, the `media`
   file and the i18n keys `whats_new.latest.<id>.title` / `.text`. The folder and the keys always say `latest`:
   they belong to the newest deck, so a release replaces them instead of adding a second set.
3. Replace the `whats_new.latest.*` keys in **every** `src/Filee.App/Assets/i18n/*.json` with the new slides' (a
   title and one or two short sentences; Chinese without fullwidth `；` / `：`); drop the keys of slides the new
   deck doesn't have.
4. In `tests/Filee.App.Tests/WhatsNewMedia.cs` replace the scenes of `Generate_latest` with a
   scene per slide (real windows driven frame by frame; start each clip on a frame that explains the slide on its
   own, since reduced motion shows only that one) and run it:

   ```
   dotnet build tests/Filee.App.Tests
   tests/Filee.App.Tests/bin/Debug/net10.0/Filee.App.Tests.exe -method "Filee.App.Tests.WhatsNewMedia.*" -explicit only
   ```

   `FILEE_WHATSNEW_ONLY=gallery,share` renders only those clips. Each file must stay under 400 KB (the test checks
   it, and `WhatsNewTests` checks all of them together stay under 4 MB); look at the first frames in
   `bin/.../screenshots/<language>/whatsnew-*.png` and at the window in `whatsnew-window-*.png`.
5. Delete the media files of slides the new deck no longer has from `Assets/WhatsNew/latest/`. Only the newest deck
   is kept, since nothing shows an older one and every deck is shipped in the app and in Setup.
6. Run `dotnet test`: `WhatsNewTests` checks that every slide's media and keys exist.

To try it in the app, build with the new version (`dotnet run --project src/Filee.App -p:Version=X.Y.Z`) against a
data folder whose settings say an older version was seen (`"whatsNewSeenVersion": "1.0.0"`, `FILEE_DATA_DIR`), or
open About → "What's new".

To try the installer locally run `pwsh build/build-installer.ps1` (output in `Releases/`; it fetches the bundled
engines, the C++ runtime and the Zig toolchain for the Explorer menu into `build/.cache`; run `build/fetch-fonts.ps1`
first). `pwsh build/build-installer.ps1 -CheckOnly` builds Setup around a stub app and installs, updates and
uninstalls it in a sandbox. To run the real Setup without touching your PC, give it a scratch folder:
`Filee-X.Y.Z-win-Setup.exe /SANDBOX=D:\scratch` (registry, Program Files, Start menu, desktop, PATH and `%APPDATA%`
all go into that folder; no administrator rights are asked for and Filee is not started). Setup's texts are the
`installer.*` keys of the app's translation files; its engine page uses the app's engine names. See
[Architecture](docs/ARCHITECTURE.md#windows-installer).
