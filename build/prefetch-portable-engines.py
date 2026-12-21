#!/usr/bin/env python3
"""Prefetches the two engines that build-portable.ps1 bundles, using curl.

fetch-portable-engines.ps1 downloads GitHub release assets through .NET's
HttpClient. On some Kylin/UOS networks those larger transfers time out or stall
on IPv6, while curl reaches them. This puts the archives in the cache the
PowerShell script reads (build/.cache/portable-downloads/<sha256>.<kind>), so the
official script still verifies and unpacks them but does no network I/O.

Only the rhwp and 7zip components are bundled by the portable package; the other
entries in engines.json are optional downloads the app fetches later.
"""

import argparse
import hashlib
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "src/Filee.Engines/Infrastructure/engines.json"
CACHE = ROOT / "build/.cache/portable-downloads"
DEFAULT_COMPONENTS = ("rhwp", "7zip")


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rid", required=True, help="Linux RID, for example linux-x64")
    parser.add_argument("--components", default=",".join(DEFAULT_COMPONENTS),
                        help="Comma-separated manifest components (default: rhwp,7zip)")
    args = parser.parse_args(argv)

    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    platform = manifest["platforms"][args.rid]["components"]
    CACHE.mkdir(parents=True, exist_ok=True)

    for name in [item.strip() for item in args.components.split(",") if item.strip()]:
        component = platform.get(name)
        if not component:
            raise SystemExit("no %s component for %s in engines.json" % (name, args.rid))
        expected = component["sha256"]
        kind = component["kind"]
        target = CACHE / (expected + "." + kind)
        if target.is_file() and sha256_file(target) == expected.lower():
            print("%s: cached (%s)" % (name, target.name), flush=True)
            continue

        partial = target.with_name(target.name + ".partial")
        if partial.exists():
            partial.unlink()
        print("%s: downloading %s" % (name, component["url"]), flush=True)
        command = [
            "curl", "-4", "-fL", "--retry", "5", "--retry-delay", "3",
            "--connect-timeout", "20", "--max-time", "900",
            "-o", str(partial), component["url"],
        ]
        try:
            subprocess.run(command, check=True)
        except subprocess.CalledProcessError:
            if partial.exists():
                partial.unlink()
            raise SystemExit("could not download %s" % name)

        actual = sha256_file(partial)
        if actual != expected.lower():
            if partial.exists():
                partial.unlink()
            raise SystemExit("checksum mismatch for %s: expected %s, got %s" % (name, expected, actual))
        partial.replace(target)
        print("%s: ready (%s)" % (name, target.name), flush=True)

    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except BrokenPipeError:
        sys.exit(1)
