#!/usr/bin/env python3
"""Builds the Linux installable packages around the portable Filee tar.gz.

The portable archive is the official build's output (build/build-portable.ps1). This
script keeps it and adds:

  .deb       dpkg package installing /opt/filee, /usr/bin/filee, a desktop entry and icon
  .rpm       rpmbuild package with the same files
  .AppImage  a single-file application built with appimagetool, with AppRun and a desktop entry

It also writes Filee-<version>-<rid>-SHA256SUMS.txt for everything it emits. The
output directory defaults to the repository's dist/ folder.

Only the Python standard library is used, and the script works on Python 3.8+.
"""

import argparse
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_MAINTAINER = os.environ.get("FILEE_PACKAGE_MAINTAINER", "btwise <tyq@qq.com>")
DEFAULT_HOMEPAGE = os.environ.get("FILEE_PACKAGE_HOMEPAGE", "https://github.com/btwise/Filee")
SUMMARY = "Filee file converter with quick drag and drop"
DESCRIPTION_LONG = (
    "Filee converts documents, images, audio, video and archives from a tray menu, "
    "a drag-and-drop donut and the file managers' context menus."
)
LICENSE_NAME = "MIT"
PACKAGE = "filee"
APP_DIR = "/opt/filee"
DESKTOP_ID = "com.filee.app"

# appimagetool 1.9.0 (AppImage/appimagetool tag 1.9.0). Pinned so packages from
# different runs use the same tool for both architectures.
APPIMAGE_TOOL_VERSION = "1.9.0"
APPIMAGE_TOOL_URL = (
    "https://github.com/AppImage/appimagetool/releases/download/"
    + APPIMAGE_TOOL_VERSION
    + "/appimagetool-{arch}.AppImage"
)
APPIMAGE_TOOL_SHA256 = {
    "x86_64": "46fdd785094c7f6e545b61afcfb0f3d98d8eab243f644b4b17698c01d06083d1",
    "aarch64": "04f45ea45b5aa07bb2b071aed9dbf7a5185d3953b11b47358c1311f11ea94a96",
}

EXCLUDED_FROM_PACKAGES = {
    "filee.portable",
    "data",
    "install.sh",
    "uninstall.sh",
    "INSTALL.txt",
}

# The app's main panel and the native libraries need these system libraries. Names
# that differ between the supported distributions are given as alternatives.
DEB_DEPENDS = [
    "libc6 (>= 2.31)",
    "libgcc-s1 | libgcc1",
    "libstdc++6",
    "libfontconfig1",
    "libfreetype6",
    "libx11-6",
    "libxi6",
    "libice6",
    "libsm6",
    "libxrandr2",
    "libxkbcommon0",
    "libxtst6",
    "libxt6",
    "libinput10",
    "libudev1",
    "libwayland-client0",
    # Debian/Ubuntu name the ICU runtime package by major version and have no
    # version-neutral runtime package. List known runtime names, newest first;
    # libicu-dev is the last-resort alternative because it depends on the
    # target distribution's current ICU runtime, covering future releases.
    "libicu78 | libicu77 | libicu76 | libicu75 | libicu74 | libicu72 | libicu70 | libicu67 | libicu66 | libicu63 | libicu-dev",
    "libssl1.1 | libssl3 | libssl3t64",
    "libgssapi-krb5-2",
    "zlib1g",
    "tzdata",
    "ca-certificates",
]

RPM_REQUIRES = [
    "glibc >= 2.31",
    "libgcc",
    "libstdc++",
    "fontconfig",
    "freetype",
    "libX11",
    "libXi",
    "libICE",
    "libSM",
    "libXrandr",
    "libxkbcommon",
    "libXtst",
    "libXt",
    "libinput",
    "libudev",
    "libwayland-client",
    "libicu",
    "openssl-libs",
    "krb5-libs",
    "zlib",
    "tzdata",
    "ca-certificates",
]

ARCHES = {
    "linux-x64": {
        "deb": "amd64",
        "rpm": "x86_64",
        "appimage": "x86_64",
        "tool": "x86_64",
    },
    "linux-arm64": {
        "deb": "arm64",
        "rpm": "aarch64",
        "appimage": "aarch64",
        "tool": "aarch64",
    },
}


def log(message):
    print(message, flush=True)


def run(command, **kwargs):
    log("+ " + " ".join(str(part) for part in command))
    return subprocess.run(command, check=True, **kwargs)


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def normalize_version(version):
    version = version.strip().lstrip("v")
    if not re.match(r"^\d+\.\d+\.\d+(?:-[0-9A-Za-z][0-9A-Za-z.-]*)?$", version):
        raise ValueError("Version must be a three-part version with an optional prerelease suffix.")
    return version


def package_version(version):
    # Both Debian and RPM sort a tilde before the plain version, so a prerelease
    # such as 2.7.0-rc.1 becomes 2.7.0~rc.1 and sorts before 2.7.0.
    return version.replace("-", "~")


def write_text(path, text, mode=0o644):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    os.chmod(path, mode)


def write_bytes(path, data, mode=0o644):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    os.chmod(path, mode)


def copy_app(source, destination):
    """Copies the application tree, leaving the portable installer bits behind."""
    destination.mkdir(parents=True)
    for entry in source.iterdir():
        if entry.name in EXCLUDED_FROM_PACKAGES:
            continue
        target = destination / entry.name
        if entry.is_symlink():
            os.symlink(os.readlink(entry), target)
        elif entry.is_dir():
            shutil.copytree(entry, target, symlinks=True)
        else:
            shutil.copy2(entry, target)


def safe_extract(tar_path, destination):
    destination.mkdir(parents=True, exist_ok=True)
    base = destination.resolve()
    with tarfile.open(tar_path, "r:gz") as archive:
        for member in archive.getmembers():
            if member.name.startswith("/") or "\x00" in member.name:
                raise ValueError("Unsafe archive member: " + member.name)
            target = (destination / member.name).resolve()
            if target != base and base not in target.parents:
                raise ValueError("Archive member escapes the output directory: " + member.name)
            if member.issym():
                link_target = (target.parent / member.linkname).resolve()
                if link_target != base and base not in link_target.parents:
                    raise ValueError("Archive symlink escapes the output directory: " + member.name)
            if member.islnk():
                link_target = (base / member.linkname).resolve()
                if link_target != base and base not in link_target.parents:
                    raise ValueError("Archive hard link escapes the output directory: " + member.name)
        archive.extractall(destination)


def desktop_entry(exec_line, include_try_exec=False):
    lines = [
        "[Desktop Entry]",
        "Type=Application",
        "Name=Filee",
        "Comment=Convert files with Filee",
        "Exec=" + exec_line,
        "Icon=filee",
        "Terminal=false",
        "Categories=Utility;",
        "StartupWMClass=Filee",
    ]
    if include_try_exec:
        lines.append("TryExec=" + APP_DIR + "/Filee")
    return "\n".join(lines) + "\n"


def apprun_script():
    return """#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
export PATH="$here:$PATH"
exec "$here/Filee" "$@"
"""


def copyright_text(license_text):
    header = (
        "Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/\n"
        "Upstream-Name: Filee\n"
        "Source: https://github.com/KnifeLemon/Filee\n"
        "\n"
        "Files: *\n"
        "Copyright: Copyright (c) Filee contributors\n"
        "License: MIT\n"
    )
    body = []
    for line in license_text.splitlines():
        body.append(" " + line if line.strip() else " .")
    return header + "\n".join(body) + "\n"


def installed_size(root):
    total = 0
    for dirpath, _, filenames in os.walk(root):
        if Path(dirpath).name == "DEBIAN":
            continue
        for filename in filenames:
            path = Path(dirpath) / filename
            try:
                if path.is_file() and not path.is_symlink():
                    total += path.stat().st_size
            except OSError:
                pass
    return (total + 1023) // 1024


def create_system_tree(package_root, work, maintainer, homepage):
    tree = work / "system-root"
    copy_app(package_root, tree / APP_DIR.lstrip("/"))

    bin_dir = tree / "usr/bin"
    bin_dir.mkdir(parents=True, exist_ok=True)
    os.symlink(APP_DIR + "/filee-cli", bin_dir / "filee")

    write_text(
        tree / "usr/share/applications" / (DESKTOP_ID + ".desktop"),
        desktop_entry(APP_DIR + "/Filee --convert %F", include_try_exec=True),
    )

    icon = package_root / "filee.png"
    if not icon.is_file():
        raise ValueError("The portable package has no filee.png icon.")
    icon_dir = tree / "usr/share/icons/hicolor/512x512/apps"
    icon_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(icon, icon_dir / "filee.png")

    docs = tree / "usr/share/doc/filee"
    docs.mkdir(parents=True, exist_ok=True)
    license_path = package_root / "LICENSE"
    license_text = license_path.read_text(encoding="utf-8") if license_path.is_file() else "MIT License\n"
    write_text(docs / "copyright", copyright_text(license_text))
    notices = package_root / "THIRD-PARTY-NOTICES.md"
    if notices.is_file():
        shutil.copy2(notices, docs / "THIRD-PARTY-NOTICES.md")
    write_text(
        docs / "LINUX-NOTES.txt",
        "Filee Linux package\n"
        "===================\n"
        "\n"
        "Application: " + APP_DIR + "/Filee\n"
        "Command line: /usr/bin/filee\n"
        "Desktop entry: /usr/share/applications/" + DESKTOP_ID + ".desktop\n"
        "\n"
        "The global gesture input hook (libuiohook) is Filee's compatibility build for\n"
        "glibc 2.31 (Kylin V10 SP1). Other bundled native engines can have their own\n"
        "glibc requirements unless they were built for the same baseline.\n",
    )
    return tree


def build_deb(tree, output, version, deb_version, arch, maintainer, homepage):
    control_dir = tree / "DEBIAN"
    control_dir.mkdir(parents=True, exist_ok=True)
    control = (
        "Package: " + PACKAGE + "\n"
        "Version: " + deb_version + "\n"
        "Section: utils\n"
        "Priority: optional\n"
        "Architecture: " + arch + "\n"
        "Maintainer: " + maintainer + "\n"
        "Installed-Size: " + str(installed_size(tree)) + "\n"
        "Depends: " + ", ".join(DEB_DEPENDS) + "\n"
        "Homepage: " + homepage + "\n"
        "Description: " + SUMMARY + "\n"
        " " + DESCRIPTION_LONG + "\n"
    )
    write_text(control_dir / "control", control)

    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        output.unlink()
    run([
        "dpkg-deb",
        "--root-owner-group",
        "-Zxz",
        "--build",
        str(tree),
        str(output),
    ])


def build_rpm(system_tree, work, output, version, rpm_version, arch, homepage):
    top = work / "rpm-top"
    for name in ("BUILD", "BUILDROOT", "RPMS", "SOURCES", "SPECS", "SRPMS"):
        (top / name).mkdir(parents=True, exist_ok=True)

    requires = "\n".join("Requires: " + item for item in RPM_REQUIRES)
    spec = (
        "%global __os_install_post %{nil}\n"
        "%global debug_package %{nil}\n"
        "Name: " + PACKAGE + "\n"
        "Version: " + rpm_version + "\n"
        "Release: 1\n"
        "Summary: " + SUMMARY + "\n"
        "License: " + LICENSE_NAME + "\n"
        "URL: " + homepage + "\n"
        "BuildArch: " + arch + "\n"
        "AutoReqProv: no\n"
        "\n"
        + requires + "\n"
        "\n"
        "%description\n" + DESCRIPTION_LONG + "\n"
        "\n"
        "%install\n"
        "rm -rf %{buildroot}\n"
        "mkdir -p %{buildroot}\n"
        "cp -a \"" + str(system_tree) + "/.\" %{buildroot}/\n"
        "\n"
        "%files\n"
        "%defattr(-,root,root,-)\n"
        + APP_DIR + "\n"
        "/usr/bin/filee\n"
        "/usr/share/applications/" + DESKTOP_ID + ".desktop\n"
        "/usr/share/icons/hicolor/512x512/apps/filee.png\n"
        "/usr/share/doc/filee\n"
    )
    spec_path = top / "SPECS" / (PACKAGE + ".spec")
    write_text(spec_path, spec)

    run([
        "rpmbuild",
        "-bb",
        "--define", "_topdir " + str(top),
        str(spec_path),
    ])

    candidates = sorted((top / "RPMS").glob("*/*.rpm"))
    if len(candidates) != 1:
        raise RuntimeError("rpmbuild produced %d RPMs, expected one" % len(candidates))
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        output.unlink()
    shutil.copy2(candidates[0], output)


def ensure_appimagetool(work, rid, supplied):
    if supplied:
        supplied = Path(supplied).resolve()
        if not supplied.is_file():
            raise ValueError("--appimage-tool does not exist: " + str(supplied))
        return supplied

    arch = ARCHES[rid]["tool"]
    expected = APPIMAGE_TOOL_SHA256.get(arch)
    if not expected:
        raise ValueError(
            "No pinned appimagetool SHA-256 for " + arch
            + "; pass --appimage-tool <file> or add the checksum to APPIMAGE_TOOL_SHA256."
        )

    cache = ROOT / "build/.cache/appimagetool" / arch / "appimagetool.AppImage"
    cache.parent.mkdir(parents=True, exist_ok=True)
    if not cache.is_file():
        partial = cache.with_name(cache.name + ".partial")
        if partial.exists():
            partial.unlink()
        url = APPIMAGE_TOOL_URL.format(arch=arch)
        log("Downloading " + url)
        run([
            "curl", "-fL", "--retry", "5", "--retry-delay", "3",
            "-o", str(partial), url,
        ])
        partial.replace(cache)
    actual = sha256_file(cache)
    if actual != expected:
        raise ValueError(
            "appimagetool checksum mismatch: expected " + expected + ", got " + actual
        )
    os.chmod(cache, 0o755)
    return cache


def appimagetool_executable(tool, work):
    if not tool.name.endswith(".AppImage"):
        return tool
    extraction = work / "appimagetool-extract"
    extraction.mkdir(parents=True, exist_ok=True)
    result = subprocess.run(
        [str(tool), "--appimage-extract"],
        cwd=str(extraction),
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    if result.returncode != 0:
        raise RuntimeError("Could not extract appimagetool:\n" + result.stdout)
    apprun = extraction / "squashfs-root" / "AppRun"
    if not apprun.is_file():
        raise RuntimeError("appimagetool extraction produced no AppRun")
    return apprun


def build_appimage(package_root, work, output, version, rid, supplied_tool):
    if shutil.which("desktop-file-validate") is None:
        raise RuntimeError(
            "desktop-file-validate is required to build an AppImage; "
            "install desktop-file-utils or run build/build-linux.sh."
        )
    appdir = work / "AppDir"
    copy_app(package_root, appdir)

    write_text(appdir / "AppRun", apprun_script(), mode=0o755)
    write_text(appdir / "filee.desktop", desktop_entry("Filee --convert %F"))
    icon = package_root / "filee.png"
    if not icon.is_file():
        raise ValueError("The portable package has no filee.png icon.")
    shutil.copy2(icon, appdir / "filee.png")
    try:
        os.symlink("filee.png", appdir / ".DirIcon")
    except FileExistsError:
        pass

    tool = ensure_appimagetool(work, rid, supplied_tool)
    executable = appimagetool_executable(tool, work)
    env = os.environ.copy()
    env["ARCH"] = ARCHES[rid]["appimage"]
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        output.unlink()
    run([
        str(executable),
        "--no-appstream",
        str(appdir),
        str(output),
    ], env=env)


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--portable-tar", required=True, type=Path, help="Filee-<version>-<rid>.tar.gz from build-portable.ps1")
    parser.add_argument("--version", required=True, help="Filee version (for example 2.7.0)")
    parser.add_argument("--rid", required=True, choices=sorted(ARCHES), help="Linux runtime identifier")
    parser.add_argument("--formats", default="tar,deb,rpm,appimage", help="Comma-separated: tar,deb,rpm,appimage")
    parser.add_argument("--output", default=str(ROOT / "dist"), help="Output directory (default: <repo>/dist)")
    parser.add_argument("--maintainer", default=DEFAULT_MAINTAINER, help="Debian/RPM package maintainer")
    parser.add_argument("--homepage", default=DEFAULT_HOMEPAGE, help="Package homepage")
    parser.add_argument("--appimage-tool", default="", help="Path to appimagetool(.AppImage); defaults to a pinned download")
    parser.add_argument("--keep-work", action="store_true", help="Keep the temporary staging directory for debugging")
    return parser.parse_args(argv)


def main(argv):
    args = parse_args(argv)
    version = normalize_version(args.version)
    formats = []
    for item in args.formats.split(","):
        item = item.strip().lower()
        if not item:
            continue
        if item not in ("tar", "deb", "rpm", "appimage"):
            raise ValueError("Unknown format: " + item)
        if item not in formats:
            formats.append(item)
    if not formats:
        raise ValueError("No package formats were requested.")

    tar_path = args.portable_tar.resolve()
    if not tar_path.is_file():
        raise ValueError("Portable archive not found: " + str(tar_path))
    output_dir = Path(args.output).resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    arch = ARCHES[args.rid]

    work_path = Path(tempfile.mkdtemp(prefix="filee-package-"))
    try:
        extracted = work_path / "portable"
        safe_extract(tar_path, extracted)
        package_name = "Filee-" + version + "-" + args.rid
        package_root = extracted / package_name
        if not package_root.is_dir():
            raise ValueError("The archive does not contain " + package_name + "/")
        for required in ("Filee", "filee-cli"):
            path = package_root / required
            if not path.is_file() or not os.access(path, os.X_OK):
                raise ValueError("The portable package has no executable " + required)

        generated = []

        if "tar" in formats:
            destination = output_dir / tar_path.name
            if destination.resolve() != tar_path:
                shutil.copy2(tar_path, destination)
            generated.append(destination)

        system_tree = None
        if "deb" in formats or "rpm" in formats:
            system_tree = create_system_tree(package_root, work_path, args.maintainer, args.homepage)

        if "rpm" in formats:
            destination = output_dir / ("Filee-" + version + "-" + args.rid + ".rpm")
            build_rpm(system_tree, work_path, destination, version, package_version(version), arch["rpm"], args.homepage)
            generated.append(destination)

        if "deb" in formats:
            destination = output_dir / ("Filee-" + version + "-" + args.rid + ".deb")
            build_deb(system_tree, destination, version, package_version(version), arch["deb"], args.maintainer, args.homepage)
            generated.append(destination)

        if "appimage" in formats:
            destination = output_dir / ("Filee-" + version + "-" + args.rid + ".AppImage")
            build_appimage(package_root, work_path, destination, version, args.rid, args.appimage_tool)
            generated.append(destination)

        sums = output_dir / ("Filee-" + version + "-" + args.rid + "-SHA256SUMS.txt")
        write_text(
            sums,
            "".join(sha256_file(path) + "  " + path.name + "\n" for path in generated),
        )
        log("")
        for path in generated + [sums]:
            log("%9d  %s" % (path.stat().st_size, path))
        return 0
    finally:
        if args.keep_work:
            log("Work directory kept: " + str(work_path))
        else:
            shutil.rmtree(work_path, ignore_errors=True)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        print("error: " + str(error), file=sys.stderr)
        sys.exit(1)
