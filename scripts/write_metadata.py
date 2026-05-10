#!/usr/bin/env python3

import json
import sys


def clean(value, default):
    text = str(value or default)
    return text.replace("\t", " ").replace("\n", " ").strip()


def format_duration(seconds):
    if seconds in (None, "", "NA"):
        return "Unknown"
    try:
        seconds = int(float(seconds))
    except (TypeError, ValueError):
        return str(seconds)

    hours, remainder = divmod(seconds, 3600)
    minutes, seconds = divmod(remainder, 60)
    if hours:
        return f"{hours}:{minutes:02d}:{seconds:02d}"
    return f"{minutes}:{seconds:02d}"


def main():
    metadata_file, raw_metadata_file, video_id, processed_at = sys.argv[1:5]

    with open(raw_metadata_file, encoding="utf-8") as handle:
        info = json.load(handle)

    metadata = {
        "video_id": video_id,
        "title": info.get("title") or "Unknown Title",
        "channel": info.get("channel") or info.get("uploader") or "Unknown Channel",
        "channel_id": info.get("channel_id") or "",
        "uploader_id": info.get("uploader_id") or "",
        "description": info.get("description") or "",
        "duration": info.get("duration_string") or format_duration(info.get("duration")),
        "duration_seconds": info.get("duration"),
        "upload_date": info.get("upload_date") or "Unknown",
        "release_timestamp": info.get("release_timestamp"),
        "timestamp": info.get("timestamp"),
        "view_count": info.get("view_count"),
        "like_count": info.get("like_count"),
        "comment_count": info.get("comment_count"),
        "thumbnail": info.get("thumbnail") or "",
        "tags": info.get("tags") or [],
        "categories": info.get("categories") or [],
        "availability": info.get("availability") or "",
        "live_status": info.get("live_status") or "",
        "webpage_url": info.get("webpage_url") or info.get("original_url") or "",
        "processed_at": processed_at,
    }

    with open(metadata_file, "w", encoding="utf-8") as handle:
        json.dump(metadata, handle, ensure_ascii=False, indent=4)

    fields = [
        clean(metadata.get("title"), "Unknown Title"),
        clean(metadata.get("channel"), "Unknown Channel"),
        clean(metadata.get("duration"), "Unknown"),
    ]
    print("\t".join(fields))


if __name__ == "__main__":
    main()
