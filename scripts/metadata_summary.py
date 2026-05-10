#!/usr/bin/env python3

import json
import sys


def clean(value, default):
    text = str(value or default)
    return text.replace("\t", " ").replace("\n", " ").strip()


def main():
    try:
        with open(sys.argv[1], encoding="utf-8") as handle:
            data = json.load(handle)
    except Exception:
        data = {}

    fields = [
        clean(data.get("title"), "Unknown Title"),
        clean(data.get("channel"), "Unknown Channel"),
        clean(data.get("duration"), "Unknown"),
    ]
    print("\t".join(fields))


if __name__ == "__main__":
    main()
