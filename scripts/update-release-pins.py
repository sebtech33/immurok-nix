#!/usr/bin/env python3

import argparse
import json
import re
import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
PINS_PATH = ROOT / "release-pins.json"
NIX_EXPR = """{ version, tag, srcHash }:
let
  pkgs = (builtins.getFlake "github:NixOS/nixpkgs/nixos-unstable").legacyPackages.x86_64-linux;
in
(pkgs.rustPlatform.buildRustPackage {
  pname = "immurok";
  inherit version;
  src = pkgs.fetchFromGitHub {
    owner = "immurok";
    repo = "app-linux-rs";
    rev = tag;
    hash = srcHash;
  };
  cargoHash = pkgs.lib.fakeHash;
}).cargoDeps
"""


def version_from_tag(tag):
    return tag.removeprefix("v")


def prefetch_source(tag):
    url = f"https://github.com/immurok/app-linux-rs/archive/refs/tags/{tag}.tar.gz"
    result = subprocess.run(
        [
            "nix",
            "--extra-experimental-features",
            "nix-command flakes",
            "store",
            "prefetch-file",
            "--unpack",
            "--json",
            url,
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    return json.loads(result.stdout)["hash"]


def prefetch_cargo(version, tag, src_hash):
    result = subprocess.run(
        [
            "nix",
            "--extra-experimental-features",
            "nix-command flakes",
            "build",
            "--impure",
            "--no-link",
            "--expr",
            NIX_EXPR,
            "--argstr",
            "version",
            version,
            "--argstr",
            "tag",
            tag,
            "--argstr",
            "srcHash",
            src_hash,
        ],
        capture_output=True,
        text=True,
    )
    match = re.search(r"got:\s*(sha256-\S+)", result.stdout + result.stderr)
    if result.returncode == 0 or match is None:
        raise RuntimeError(
            f"Could not determine Cargo hash for {tag}:\n{result.stdout}{result.stderr}"
        )
    return match.group(1)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--tag", action="append", default=[])
    parser.add_argument("--latest-stable-tag", required=True)
    parser.add_argument("--latest-beta-tag")
    args = parser.parse_args()

    pins = json.loads(PINS_PATH.read_text())
    tags = list(dict.fromkeys(
        args.tag + [args.latest_stable_tag]
        + ([args.latest_beta_tag] if args.latest_beta_tag else [])
    ))

    for tag in tags:
        version = version_from_tag(tag)
        existing = pins["versions"].get(version)
        if existing is not None and existing["tag"] == tag:
            continue
        src_hash = prefetch_source(tag)
        cargo_hash = prefetch_cargo(version, tag, src_hash)
        pins["versions"][version] = {
            "tag": tag,
            "srcHash": src_hash,
            "cargoHash": cargo_hash,
        }
        print(f"Pinned {tag}")

    pins["latestStable"] = version_from_tag(args.latest_stable_tag)
    if args.latest_beta_tag:
        pins["latestBeta"] = version_from_tag(args.latest_beta_tag)

    for channel in ("latestStable", "latestBeta"):
        if pins[channel] not in pins["versions"]:
            raise RuntimeError(f"{channel} does not reference a pinned version")

    temp_path = PINS_PATH.with_suffix(".json.tmp")
    temp_path.write_text(json.dumps(pins, indent=2, sort_keys=True) + "\n")
    temp_path.replace(PINS_PATH)


if __name__ == "__main__":
    main()
