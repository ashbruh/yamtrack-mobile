#!/usr/bin/env python3
"""Add a release to the AltStore/SideStore/FlareStore source (docs/source.json).

Version, build number, bundle id and minimum iOS are read from the IPA itself,
so the source always matches what AltStore/SideStore verify on install.

    scripts/update_source.py --ipa Yamtrack-1.0.0.ipa \
        --download-url https://github.com/<owner>/<repo>/releases/download/v1.0.0/Yamtrack-1.0.0.ipa \
        --date 2026-12-02T12:24:54Z --notes-file notes.md
"""

import argparse
import json
import plistlib
import re
import zipfile
from datetime import datetime, timezone
from pathlib import Path

SOURCE = Path(__file__).resolve().parent.parent / "docs" / "source.json"


def read_info_plist(ipa: Path) -> dict:
    with zipfile.ZipFile(ipa) as zf:
        name = next(
            n for n in zf.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)
        )
        return plistlib.loads(zf.read(name))


def clean_notes(text: str) -> str:
    """Release notes as plain text (AltStore renders them unformatted)."""
    text = re.sub(r"<!--.*?-->", "", text, flags=re.S)
    text = re.sub(r"\*\*(.+?)\*\*", r"\1", text)
    text = re.sub(r"^#+\s*", "", text, flags=re.M)
    text = re.sub(r"https://github\.com/\S+/compare/\S+", "", text)
    lines = [line.rstrip() for line in text.strip().splitlines()]
    return "\n".join(line for line in lines if line and "Full Changelog" not in line)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--ipa", required=True, type=Path)
    parser.add_argument("--download-url", required=True)
    parser.add_argument("--date", default=None, help="ISO 8601 release date")
    parser.add_argument("--notes", default="")
    parser.add_argument("--notes-file", type=Path)
    parser.add_argument("--source", type=Path, default=SOURCE)
    args = parser.parse_args()

    info = read_info_plist(args.ipa)
    notes = args.notes_file.read_text() if args.notes_file else args.notes
    notes = clean_notes(notes) or f"Yamtrack {info['CFBundleShortVersionString']}"
    date = args.date or datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    source = json.loads(args.source.read_text())
    app = next(a for a in source["apps"] if a["bundleIdentifier"] == info["CFBundleIdentifier"])

    entry = {
        "version": info["CFBundleShortVersionString"],
        "buildVersion": str(info["CFBundleVersion"]),
        "date": date,
        "localizedDescription": notes,
        "downloadURL": args.download_url,
        "size": args.ipa.stat().st_size,
        "minOSVersion": info.get("MinimumOSVersion", "17.0"),
    }
    versions = [
        v for v in app.get("versions", [])
        if (v["version"], v.get("buildVersion")) != (entry["version"], entry["buildVersion"])
    ]
    app["versions"] = [entry, *versions]

    # Legacy single-version fields read by older AltStore builds, ESign, FlareStore...
    app.update(
        {
            "version": entry["version"],
            "versionDate": entry["date"],
            "versionDescription": entry["localizedDescription"],
            "downloadURL": entry["downloadURL"],
            "size": entry["size"],
        },
    )

    args.source.write_text(json.dumps(source, indent=2, ensure_ascii=False) + "\n")
    print(f"Source updated: {entry['version']} ({entry['buildVersion']}), {entry['size']} bytes")


if __name__ == "__main__":
    main()
