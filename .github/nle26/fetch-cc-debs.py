#!/usr/bin/env python3
"""Download the exact Ubuntu 24.04 gcc/g++/binutils/make debs MIL's apt already resolved.

Run on russia-web (or any host that can reach Launchpad/kernel.org). Never prints secrets.
"""
from __future__ import annotations

import sys
import urllib.error
import urllib.request
from pathlib import Path

# (name, version with optional epoch, source pool dir under pool/main/)
PACKAGES = [
    ("binutils", "2.42-4ubuntu2.10", "b/binutils"),
    ("binutils-common", "2.42-4ubuntu2.10", "b/binutils"),
    ("binutils-x86-64-linux-gnu", "2.42-4ubuntu2.10", "b/binutils"),
    ("cpp", "4:13.2.0-7ubuntu1", "g/gcc-defaults"),
    ("cpp-13", "13.3.0-6ubuntu2~24.04.1", "g/gcc-13"),
    ("cpp-13-x86-64-linux-gnu", "13.3.0-6ubuntu2~24.04.1", "g/gcc-13"),
    ("cpp-x86-64-linux-gnu", "4:13.2.0-7ubuntu1", "g/gcc-defaults"),
    ("g++", "4:13.2.0-7ubuntu1", "g/gcc-defaults"),
    ("g++-13", "13.3.0-6ubuntu2~24.04.1", "g/gcc-13"),
    ("g++-13-x86-64-linux-gnu", "13.3.0-6ubuntu2~24.04.1", "g/gcc-13"),
    ("g++-x86-64-linux-gnu", "4:13.2.0-7ubuntu1", "g/gcc-defaults"),
    ("gcc", "4:13.2.0-7ubuntu1", "g/gcc-defaults"),
    ("gcc-13", "13.3.0-6ubuntu2~24.04.1", "g/gcc-13"),
    ("gcc-13-base", "13.3.0-6ubuntu2~24.04.1", "g/gcc-13"),
    ("gcc-13-x86-64-linux-gnu", "13.3.0-6ubuntu2~24.04.1", "g/gcc-13"),
    ("gcc-x86-64-linux-gnu", "4:13.2.0-7ubuntu1", "g/gcc-defaults"),
    ("libasan8", "14.2.0-4ubuntu2~24.04.1", "g/gcc-14"),
    ("libatomic1", "14.2.0-4ubuntu2~24.04.1", "g/gcc-14"),
    ("libbinutils", "2.42-4ubuntu2.10", "b/binutils"),
    ("libcc1-0", "14.2.0-4ubuntu2~24.04.1", "g/gcc-14"),
    ("libctf-nobfd0", "2.42-4ubuntu2.10", "b/binutils"),
    ("libctf0", "2.42-4ubuntu2.10", "b/binutils"),
    ("libgcc-13-dev", "13.3.0-6ubuntu2~24.04.1", "g/gcc-13"),
    ("libgomp1", "14.2.0-4ubuntu2~24.04.1", "g/gcc-14"),
    ("libgprofng0", "2.42-4ubuntu2.10", "b/binutils"),
    ("libhwasan0", "14.2.0-4ubuntu2~24.04.1", "g/gcc-14"),
    ("libisl23", "0.26-3build1.1", "i/isl"),
    ("libitm1", "14.2.0-4ubuntu2~24.04.1", "g/gcc-14"),
    ("liblsan0", "14.2.0-4ubuntu2~24.04.1", "g/gcc-14"),
    ("libmpc3", "1.3.1-1build1.1", "m/mpclib3"),
    ("libquadmath0", "14.2.0-4ubuntu2~24.04.1", "g/gcc-14"),
    ("libsframe1", "2.42-4ubuntu2.10", "b/binutils"),
    ("libstdc++-13-dev", "13.3.0-6ubuntu2~24.04.1", "g/gcc-13"),
    ("libtsan2", "14.2.0-4ubuntu2~24.04.1", "g/gcc-14"),
    ("libubsan1", "14.2.0-4ubuntu2~24.04.1", "g/gcc-14"),
    ("make", "4.3-4.1build2", "m/make-dfsg"),
]


def filename(name: str, ver: str) -> str:
    return f"{name}_{ver.split(':', 1)[-1]}_amd64.deb"


def urls(name: str, ver: str, pool: str) -> list[str]:
    fn = filename(name, ver)
    return [
        f"https://launchpad.net/ubuntu/+archive/primary/+files/{fn}",
        f"https://mirrors.edge.kernel.org/ubuntu/pool/main/{pool}/{fn}",
        f"https://mirror.yandex.ru/ubuntu/pool/main/{pool}/{fn}",
        f"http://archive.ubuntu.com/ubuntu/pool/main/{pool}/{fn}",
    ]


def fetch(url: str, dest: Path) -> bool:
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "nle26-cc-fetch/1.0"})
        with urllib.request.urlopen(req, timeout=45) as r:
            data = r.read()
        if len(data) < 64 or data[:4] == b"<!DO" or data[:5] == b"<html":
            return False
        dest.write_bytes(data)
        return True
    except (urllib.error.URLError, urllib.error.HTTPError, TimeoutError, OSError):
        return False


def main() -> int:
    out = Path(sys.argv[1] if len(sys.argv) > 1 else "/tmp/mil-cc-debs")
    out.mkdir(parents=True, exist_ok=True)
    missing = []
    for name, ver, pool in PACKAGES:
        dest = out / filename(name, ver)
        if dest.exists() and dest.stat().st_size > 64:
            print(f"HAVE {dest.name} {dest.stat().st_size}")
            continue
        ok = False
        for url in urls(name, ver, pool):
            print(f"GET {dest.name} via {url}")
            if fetch(url, dest):
                print(f"OK {dest.name} {dest.stat().st_size}")
                ok = True
                break
        if not ok:
            missing.append(dest.name)
            print(f"FAIL {dest.name}")
    print(f"DOWNLOADED={len(PACKAGES) - len(missing)} MISSING={len(missing)}")
    for m in missing:
        print("MISSING", m)
    return 0 if not missing else 1


if __name__ == "__main__":
    raise SystemExit(main())
