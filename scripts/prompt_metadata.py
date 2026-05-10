#!/usr/bin/env python3

import json
import sys


def clean(value, default):
    text = str(value or default)
    return text.replace("\t", " ").replace("\n", " ").strip()


def main():
    metadata_file, output_file = sys.argv[1:3]
    try:
        with open(metadata_file, encoding="utf-8") as handle:
            data = json.load(handle)
    except Exception:
        data = {}

    payload = {
        "title": clean(data.get("title"), "YouTube Video"),
        "channel": clean(data.get("channel"), ""),
        "description": str(data.get("description") or ""),
    }

    with open(output_file, "w", encoding="utf-8") as handle:
        json.dump(payload, handle, ensure_ascii=False)


if __name__ == "__main__":
    main()
