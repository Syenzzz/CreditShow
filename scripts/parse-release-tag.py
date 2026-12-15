#!/usr/bin/env python3
"""Strict release tag & version parser shared by CI, Release workflow, and macOS packaging.

Supported formats:
  - Stable:     vMAJOR.MINOR.PATCH                (e.g. v1.1.0)
  - Prerelease: vMAJOR.MINOR.PATCH-(alpha|beta|rc).N (e.g. v1.1.0-beta.1)

When --allow-bare is passed, a leading 'v' is optional (used by package-app.sh).
"""

import argparse
import json
import re
import sys

STRICT_VERSION_RE = re.compile(
    r"^(?P<major>0|[1-9][0-9]*)\.(?P<minor>0|[1-9][0-9]*)\.(?P<patch>0|[1-9][0-9]*)"
    r"(?:-(?P<channel>alpha|beta|rc)\.(?P<pre_num>[1-9][0-9]*))?$"
)

STAGE_OFFSETS = {
    "alpha": 100,
    "beta": 200,
    "rc": 300,
}


def parse_version(raw: str, require_v_prefix: bool) -> dict:
    text = (raw or "").strip()
    if not text:
        raise ValueError("Version/tag is empty.")

    if require_v_prefix:
        if not text.startswith("v"):
            raise ValueError(f"Release tag must start with lowercase 'v': {text!r}")
        bare = text[1:]
    else:
        bare = text[1:] if text.startswith(("v", "V")) else text

    match = STRICT_VERSION_RE.match(bare)
    if not match:
        raise ValueError(
            f"Unsupported version format {raw!r}. Expected vX.Y.Z or vX.Y.Z-(alpha|beta|rc).N (N >= 1)."
        )

    major = int(match.group("major"))
    minor = int(match.group("minor"))
    patch = int(match.group("patch"))
    channel = match.group("channel")
    pre_num_raw = match.group("pre_num")

    if major > 999 or minor > 999 or patch > 999:
        raise ValueError(f"Version component exceeds 999: {raw!r}")

    is_prerelease = channel is not None
    if is_prerelease:
        pre_num = int(pre_num_raw)
        if pre_num > 99:
            raise ValueError(f"Prerelease iteration exceeds 99: {raw!r}")
        stage_code = STAGE_OFFSETS[channel] + pre_num
        full_version = f"{major}.{minor}.{patch}-{channel}.{pre_num}"
    else:
        stage_code = 999
        full_version = f"{major}.{minor}.{patch}"

    short_version = f"{major}.{minor}.{patch}"
    # Strictly monotonic numeric CFBundleVersion:
    # 1.1.0-alpha.1 (1001000101) < 1.1.0-beta.1 (1001000201) < 1.1.0-rc.1 (1001000301) < 1.1.0 (1001000999)
    bundle_version_num = ((major * 1000 + minor) * 1000 + patch) * 1000 + stage_code

    return {
        "tag": f"v{full_version}",
        "version": full_version,
        "short_version": short_version,
        "bundle_version": str(bundle_version_num),
        "is_prerelease": is_prerelease,
        "make_latest": "false" if is_prerelease else "true",
        "channel": channel or "stable",
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Validate and parse CreditShow release tags/versions.")
    parser.add_argument("value", help="Tag or version string (e.g. v1.1.0-beta.1)")
    parser.add_argument(
        "--allow-bare",
        action="store_true",
        help="Allow version without leading 'v' (for local packaging).",
    )
    parser.add_argument(
        "--format",
        choices=("json", "github-output", "shell"),
        default="json",
        help="Output format.",
    )
    args = parser.parse_args()

    try:
        info = parse_version(args.value, require_v_prefix=not args.allow_bare)
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    if args.format == "json":
        print(json.dumps(info, ensure_ascii=False))
    elif args.format == "github-output":
        print(f"tag={info['tag']}")
        print(f"version={info['version']}")
        print(f"short_version={info['short_version']}")
        print(f"bundle_version={info['bundle_version']}")
        print(f"is_prerelease={'true' if info['is_prerelease'] else 'false'}")
        print(f"make_latest={info['make_latest']}")
        print(f"channel={info['channel']}")
    elif args.format == "shell":
        print(f"TAG='{info['tag']}'")
        print(f"VERSION='{info['version']}'")
        print(f"SHORT_VERSION='{info['short_version']}'")
        print(f"BUNDLE_VERSION='{info['bundle_version']}'")
        print(f"IS_PRERELEASE='{'true' if info['is_prerelease'] else 'false'}'")
        print(f"MAKE_LATEST='{info['make_latest']}'")
        print(f"CHANNEL='{info['channel']}'")
    return 0


if __name__ == "__main__":
    sys.exit(main())
