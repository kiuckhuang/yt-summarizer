#!/usr/bin/env python3

import json
import sys


def main():
    json_file, path = sys.argv[1:3]

    if json_file == "-":
        data = json.load(sys.stdin)
    else:
        with open(json_file, encoding="utf-8") as handle:
            data = json.load(handle)

    value = data
    for part in path.split("."):
        if isinstance(value, list):
            value = value[int(part)]
        else:
            value = value[part]

    if isinstance(value, (dict, list)):
        print(json.dumps(value, ensure_ascii=False))
    elif value is None:
        print("")
    else:
        print(value)


if __name__ == "__main__":
    main()
