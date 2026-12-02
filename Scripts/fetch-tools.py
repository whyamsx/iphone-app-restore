#!/usr/bin/env python3
import hashlib
import json
from pathlib import Path
import sys
from urllib.parse import urlparse
from urllib.request import Request, urlopen


def fetch(url, headers=None):
    with urlopen(Request(url, headers=headers or {}), timeout=45) as response:
        return response.read()


def download(url, expected_digest, destination, headers=None):
    data = destination.read_bytes() if destination.exists() else fetch(url, headers)
    if hashlib.sha256(data).hexdigest() != expected_digest:
        raise ValueError(f"SHA-256 mismatch for {destination.name}")
    destination.write_bytes(data)


def fetch_ipatool(directory):
    release = "https://github.com/majd/ipatool/releases/download/v2.8.1/ipatool-2.8.1-macos-arm64.tar.gz"
    digest = "3ad673375ea6bc479df0340df03950c3f6669ab554466b05e4bb99b3369d0dd2"
    download(release, digest, directory / "ipatool.tar.gz")
    license_url = "https://raw.githubusercontent.com/majd/ipatool/v2.8.1/LICENSE"
    (directory / "ipatool.LICENSE").write_bytes(fetch(license_url))


def fetch_usb_tools(directory):
    pending = ["ideviceinstaller"]
    visited = set()
    while pending:
        formula = pending.pop()
        if formula in visited:
            continue
        metadata = json.loads(fetch(f"https://formulae.brew.sh/api/formula/{formula}.json"))
        bottles = metadata["bottle"]["stable"]["files"]
        bottle = bottles.get("arm64_tahoe") or bottles.get("all") or bottles.get("arm64_sequoia")
        if not bottle:
            raise ValueError(f"Missing compatible bottle for {formula}")
        url = bottle["url"]
        parsed = urlparse(url)
        if parsed.scheme != "https" or parsed.hostname != "ghcr.io" or not parsed.path.startswith("/v2/homebrew/core/"):
            raise ValueError(f"Unexpected package registry for {formula}")
        scope = parsed.path.removeprefix("/v2/").split("/blobs/", 1)[0]
        token_url = f"https://ghcr.io/token?service=ghcr.io&scope=repository:{scope}:pull"
        token = json.loads(fetch(token_url))["token"]
        download(url, bottle["sha256"], directory / f"{formula}.tar.gz", {"Authorization": f"Bearer {token}"})
        print(formula, metadata["versions"]["stable"], flush=True)
        visited.add(formula)
        pending.extend(metadata["dependencies"])


if __name__ == "__main__":
    output = Path(sys.argv[1])
    output.mkdir(parents=True, exist_ok=True)
    fetch_ipatool(output)
    fetch_usb_tools(output)
