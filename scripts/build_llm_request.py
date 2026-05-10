#!/usr/bin/env python3

import json
import sys


def main():
    prompt_file, transcript_file, request_file, model = sys.argv[1:5]

    with open(prompt_file, encoding="utf-8") as handle:
        prompt = handle.read()

    with open(transcript_file, encoding="utf-8") as handle:
        transcript = handle.read()

    messages = [
        {"role": "system", "content": "You are a helpful assistant that summarizes YouTube videos."},
        {"role": "user", "content": prompt + "\n\nTranscript:\n" + transcript},
    ]

    with open(request_file, "w", encoding="utf-8") as handle:
        json.dump({"model": model, "messages": messages}, handle, ensure_ascii=False)


if __name__ == "__main__":
    main()
