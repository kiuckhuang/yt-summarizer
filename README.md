# yt-summarizer

YouTube video summarizer with smart transcript extraction and AI-powered summaries.

## Features

- **Smart transcript extraction**: Tries YouTube built-in captions first (instant, free), falls back to Whisper
- **Cantonese support**: Fine-tuned Whisper model for Cantonese videos
- **Multiple output formats**: Markdown, HTML, JSON
- **Metadata-aware**: Includes video title, channel, description in prompt for better context
- **Caching**: Reuses existing captions, transcripts, and summaries
- **Lower request profile**: Uses a single metadata extraction pass and skips YouTube manifest extraction when only metadata/captions are needed
- **Model fallback**: Tries multiple LLM models automatically

## Quick Start

### 1. Install Dependencies

```bash
# Core tools
brew install yt-dlp whisper-cpp

# Or for faster transcription:
pip install faster-whisper
```

### 2. Download Whisper Model

```bash
# Option A: Cantonese fine-tuned (best for Cantonese videos)
./download-model.sh cantonese

# Option B: Standard large-v3-turbo (best for English/general)
./download-model.sh standard

# Option C: Distil-Whisper (fastest, 95% quality)
./download-model.sh distil
```

### 3. Configure LLM (Portable .env Setup)

```bash
# Copy the example config
cp .env.example .env

# Edit .env with your API credentials
nano .env
```

`yt-dlp` request behavior:

- Metadata is fetched once per video and cached in `output/summaries/<video_id>.json`
- Caption and metadata passes use `youtube:skip=hls,dash` to avoid manifest requests that are unnecessary for summarization
- `--ultra-low-request` also uses `player_skip=initial_data`, which reduces requests further but may drop some metadata on certain videos
- `--summary-style dense` produces exhaustive study-note style output; `--summary-style balanced` is shorter and more selective
- If that is too aggressive for a specific video, set `YT_DLP_YOUTUBE_LIGHT_EXTRACTOR_ARGS=""` in `.env`
- You can separately tune the ultra mode with `YT_DLP_YOUTUBE_ULTRA_LIGHT_EXTRACTOR_ARGS` in `.env`

**Example `.env` files:**

```bash
# OpenAI
LLM_API_BASE="https://api.openai.com/v1"
LLM_API_KEY="sk-..."
LLM_MODEL="gpt-4o-mini"

# Google Gemini
LLM_API_BASE="https://generativelanguage.googleapis.com/v1beta/openai"
LLM_API_KEY="AIza..."
LLM_MODEL="gemini-2.0-flash"

# Groq (free, fast)
LLM_API_BASE="https://api.groq.com/openai/v1"
LLM_API_KEY="gsk_..."
LLM_MODEL="llama-3.1-8b-instant"

# Local server (no key needed)
LLM_API_BASE="http://localhost:8000/v1"
LLM_API_KEY=""
LLM_MODEL="qwen2.5:7b"
```

### 4. Summarize a Video

```bash
# Basic usage
./yt-summarize.sh https://www.youtube.com/watch?v=dQw4w9WgXcQ

# With options
./yt-summarize.sh dQw4w9WgXcQ -o ./summaries -f markdown -l "Traditional Chinese"

# Balanced summary style
./yt-summarize.sh dQw4w9WgXcQ --summary-style balanced

# Skip Whisper (captions only)
./yt-summarize.sh https://youtu.be/XXX --skip-whisper

# Whisper only (no captions)
./yt-summarize.sh https://youtube.com/shorts/XXX --whisper-only

# Clean up temp files after processing
./yt-summarize.sh https://youtube.com/watch?v=XXX --cleanup

# Reduce metadata/caption extractor requests further
./yt-summarize.sh https://youtu.be/XXX --ultra-low-request --skip-whisper
```

## Pipeline

```
YouTube URL
    │
    ├── Fetch metadata (title, description, channel)
    │
    ├── Try: YouTube built-in captions (instant, free)
    │       └── Not found? → Whisper transcription
    │
    ├── Clean transcript (strip timestamps)
    │
    └── LLM summary with:
        ├── Video context (title, description)
        ├── User-specified output language
        └── Structured output (markdown/html/json)
```

## Output Structure

```
output/
├── captions/           # YouTube built-in captions (SRT)
├── transcripts/        # Clean transcripts (TXT)
├── summaries/          # AI-generated summaries
│   ├── {video_id}.md   # Markdown summary
│   ├── {video_id}.json # Video metadata
│   └── ...
└── temp/               # Temporary files (audio, etc.)
```

## Models

| Model | Size | Speed | Best For |
|-------|------|-------|----------|
| `whisper-large-v3-turbo` | 1.5GB | Fast | General purpose |
| `whisper-large-v3-cantonese` | 1.5GB | Fast | Cantonese videos |
| `distil-large-v3` | 780MB | 6x faster | Speed/quality balance |

## Supported LLM Providers

Any OpenAI-compatible API works:

| Provider | API Base | Example Models | Notes |
|----------|----------|----------------|-------|
| **OpenAI** | `https://api.openai.com/v1` | `gpt-4o`, `gpt-4o-mini` | Paid, best quality |
| **Google Gemini** | `https://generativelanguage.googleapis.com/v1beta/openai` | `gemini-2.0-flash` | Free tier available |
| **Groq** | `https://api.groq.com/openai/v1` | `llama-3.1-8b-instant` | Free, blazing fast |
| **DeepSeek** | `https://api.deepseek.com/v1` | `deepseek-chat` | Cheap, good quality |
| **Local** | `http://localhost:8000/v1` | Any model | No API key needed |

## Requirements

- macOS or Linux
- `yt-dlp` for video download/metadata
- `whisper-cpp` or `faster-whisper` for transcription
- `curl` for API calls (pre-installed on most systems)
- `python3` for JSON processing
- ~2GB RAM minimum (4GB+ recommended for large models)

## Requirements

- macOS or Linux
- `yt-dlp` for video download/metadata
- `whisper-cpp` or `faster-whisper` for transcription
- `llm` CLI for LLM access
- ~2GB RAM minimum (4GB+ recommended for large models)
