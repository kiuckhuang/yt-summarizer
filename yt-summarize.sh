#!/usr/bin/env bash
#
# yt-summarize.sh — YouTube Video Summarizer
#
# Pipeline:
#   1. Fetch video metadata (title, description, channel)
#   2. Try YouTube built-in captions (instant, free)
#   3. Fallback: Faster Whisper transcription
#   4. LLM summary with video context
#
# Usage:
#   ./yt-summarize.sh <YouTube_URL_or_VIDEO_ID> [options]
#
# Options:
#   -m, --model <path>        Whisper model path (default: ./models/whisper-large-v3-cantonese.bf16.bin)
#   -o, --output <dir>        Output directory (default: ./output)
#   -f, --format <format>     Output format: markdown (default), html, json
#   -l, --language <lang>     Output language (default: auto-detect from video)
#   -s, --skip-whisper        Skip Whisper, use captions only
#   -w, --whisper-only        Use Whisper only, skip captions
#   -c, --cleanup             Clean up temporary files after processing
#   -r, --retry-captions      Retry caption extraction with multiple languages
#   -h, --help                Show this help message
#
# Examples:
#   ./yt-summarize.sh https://www.youtube.com/watch?v=dQw4w9WgXcQ
#   ./yt-summarize.sh dQw4w9WgXcQ -o ./summaries -f markdown
#   ./yt-summarize.sh https://youtu.be/XXX --skip-whisper
#   ./yt-summarize.sh https://youtube.com/shorts/XXX --whisper-only

set -euo pipefail

# ─── Configuration ───────────────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_MODEL="${SCRIPT_DIR}/models/whisper-large-v3-cantonese.bf16.bin"
DEFAULT_OUTPUT="${SCRIPT_DIR}/output"
DEFAULT_FORMAT="markdown"
DEFAULT_LANGUAGE="auto"

# Load .env file if it exists (portable LLM config)
if [[ -f "${SCRIPT_DIR}/.env" ]]; then
    set -a
    source "${SCRIPT_DIR}/.env"
    set +a
fi

# LLM defaults (override with .env)
LLM_API_BASE="${LLM_API_BASE:-https://api.openai.com/v1}"
LLM_API_KEY="${LLM_API_KEY:-}"
LLM_MODEL="${LLM_MODEL:-gpt-4o-mini}"

# Caption language preference (override with .env)
CAPTION_LANGUAGES="${CAPTION_LANGS:-yue,zh-Hant,zh-Hans,en}"

# Detected caption language (set during caption extraction)
DETECTED_CAPTION_LANG=""

# ─── Color Output ────────────────────────────────────────────────────────────

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

info()  { echo -e "${BLUE}[INFO]${NC} $*"; }
ok()    { echo -e "${GREEN}[✓]${NC} $*"; }
warn()  { echo -e "${YELLOW}[!]${NC} $*"; }
error() { echo -e "${RED}[✗]${NC} $*" >&2; }

# ─── Help ────────────────────────────────────────────────────────────────────

show_help() {
    head -24 "$0" | grep '^#' | sed 's/^# \?//'
    exit 0
}

# ─── Argument Parsing ────────────────────────────────────────────────────────

MODEL_PATH="${DEFAULT_MODEL}"
OUTPUT_DIR="${DEFAULT_OUTPUT}"
FORMAT="${DEFAULT_FORMAT}"
LANGUAGE="${DEFAULT_LANGUAGE}"
SKIP_WHISPER=false
WHISPER_ONLY=false
CLEANUP=false
RETRY_CAPTIONS=false
YT_URL=""

while [[ $# -gt 0 ]]; do
    case $1 in
        -h|--help) show_help ;;
        -m|--model) MODEL_PATH="$2"; shift ;;
        -o|--output) OUTPUT_DIR="$2"; shift ;;
        -f|--format) FORMAT="$2"; shift ;;
        -l|--language) LANGUAGE="$2"; shift ;;
        -s|--skip-whisper) SKIP_WHISPER=true ;;
        -w|--whisper-only) WHISPER_ONLY=true ;;
        -c|--cleanup) CLEANUP=true ;;
        -r|--retry-captions) RETRY_CAPTIONS=true ;;
        -*) error "Unknown option: $1"; show_help ;;
        *) YT_URL="$1" ;;
    esac
    shift
done

if [[ -z "${YT_URL}" ]]; then
    error "YouTube URL or video ID is required"
    show_help
fi

# ─── Video ID Extraction ─────────────────────────────────────────────────────

extract_video_id() {
    local input="$1"
    local video_id=""

    # Direct video ID (11 chars: letters, numbers, _, -)
    if [[ "${input}" =~ ^[A-Za-z0-9_-]{11}$ ]]; then
        echo "${input}"
        return
    fi

    # Various YouTube URL formats
    local regex='(youtu\.be/|youtube\.com/(watch\?v=|embed/|v/|shorts/|shorts\?v=|.*[?&]v=))([A-Za-z0-9_-]{11})'
    if [[ "${input}" =~ $regex ]]; then
        echo "${BASH_REMATCH[3]}"
        return
    fi

    error "Could not extract video ID from: ${input}"
    exit 1
}

VIDEO_ID="$(extract_video_id "${YT_URL}")"
info "Video ID: ${VIDEO_ID}"

# ─── Directory Setup ─────────────────────────────────────────────────────────

mkdir -p "${OUTPUT_DIR}/captions"
mkdir -p "${OUTPUT_DIR}/transcripts"
mkdir -p "${OUTPUT_DIR}/summaries"
mkdir -p "${OUTPUT_DIR}/temp"

CAPTION_DIR="${OUTPUT_DIR}/captions"
TRANSCRIPT_DIR="${OUTPUT_DIR}/transcripts"
SUMMARY_DIR="${OUTPUT_DIR}/summaries"
TEMP_DIR="${OUTPUT_DIR}/temp"

CAPTION_FILE="${CAPTION_DIR}/${VIDEO_ID}.srt"
TRANSCRIPT_FILE="${TRANSCRIPT_DIR}/${VIDEO_ID}.txt"
SUMMARY_FILE="${SUMMARY_DIR}/${VIDEO_ID}.${FORMAT}"
METADATA_FILE="${SUMMARY_DIR}/${VIDEO_ID}.json"

# ─── Step 1: Fetch Video Metadata ────────────────────────────────────────────

fetch_metadata() {
    info "Fetching video metadata..."

    local title channel description duration upload_date

    # Try to get metadata using yt-dlp
    if command -v yt-dlp &>/dev/null; then
        title=$(yt-dlp --print title --no-warnings "${YT_URL}" 2>/dev/null || echo "Unknown Title")
        channel=$(yt-dlp --print uploader --no-warnings "${YT_URL}" 2>/dev/null || echo "Unknown Channel")
        description=$(yt-dlp --print description --no-warnings "${YT_URL}" 2>/dev/null || echo "")
        duration=$(yt-dlp --print duration_string --no-warnings "${YT_URL}" 2>/dev/null || echo "Unknown")
        upload_date=$(yt-dlp --print upload_date --no-warnings "${YT_URL}" 2>/dev/null || echo "Unknown")

        # Save metadata using python3 for proper JSON encoding
        python3 -c "
import json
metadata = {
    'video_id': '${VIDEO_ID}',
    'title': '''${title}''',
    'channel': '''${channel}''',
    'description': '''${description}''',
    'duration': '${duration}',
    'upload_date': '${upload_date}',
    'processed_at': '$(date -u +%Y-%m-%dT%H:%M:%SZ)'
}
with open('${METADATA_FILE}', 'w', encoding='utf-8') as f:
    json.dump(metadata, f, ensure_ascii=False, indent=4)
"
        ok "Title: ${title}"
        ok "Channel: ${channel}"
        ok "Duration: ${duration}"
    else
        warn "yt-dlp not found, skipping metadata fetch"
        title="Unknown Title"
        channel="Unknown Channel"
        description=""
        duration="Unknown"
    fi
}

# ─── Step 2: Get Transcript ──────────────────────────────────────────────────

# Try YouTube's built-in captions (instant, free, often better than Whisper)
# Sets DETECTED_CAPTION_LANG to the language code of the captions used
try_captions() {
    info "Attempting to extract YouTube built-in captions..."

    # Check if we already have a valid caption file
    if [[ -f "${CAPTION_FILE}" ]] && [[ -s "${CAPTION_FILE}" ]]; then
        ok "Reusing existing captions: ${CAPTION_FILE}"
        return 0
    fi

    local langs="${CAPTION_LANGUAGES}"
    if [[ "${RETRY_CAPTIONS}" == true ]]; then
        # Try more languages
        langs="zh-Hant,zh-Hans,en,ja,ko,fr,de,es,pt,ru,ar,hi"
    fi

    # Download captions using yt-dlp (only subtitles, no video/audio)
    yt-dlp \
        --write-sub \
        --write-auto-sub \
        --sub-format srt \
        --sub-lang "${langs}" \
        -o "${CAPTION_DIR}/${VIDEO_ID}" \
        "${YT_URL}" 2>/dev/null

    # Check if we got any captions
    local caption_files=("${CAPTION_DIR}/${VIDEO_ID}"*.srt)
    if [[ -e "${caption_files[0]}" ]]; then
        # Pick the best caption file (prefer manual over auto, prefer target language)
        local best_caption=""
        for f in "${caption_files[@]}"; do
            if [[ -f "$f" ]] && [[ -s "$f" ]]; then
                best_caption="$f"
                # Prefer non-auto captions
                if [[ ! "$f" =~ \.auto\. ]]; then
                    best_caption="$f"
                    break
                fi
            fi
        done

        if [[ -n "${best_caption}" ]]; then
            cp "${best_caption}" "${CAPTION_FILE}"
            # Extract language code from filename (e.g., Lq-wedAiffo.zh-Hant.srt -> zh-Hant)
            local lang_code
            lang_code=$(basename "${best_caption}" | sed -E 's/^[^\.]+\.([^\.]+)\.srt$/\1/')
            DETECTED_CAPTION_LANG="${lang_code}"
            ok "Captions extracted: ${best_caption} (lang: ${lang_code})"
            # Clean up extra caption files
            for f in "${caption_files[@]}"; do
                [[ "$f" != "${best_caption}" ]] && rm -f "$f"
            done
            return 0
        fi
    fi

    warn "No captions found for this video"
    return 1
}

# Fallback: Transcribe with Whisper
transcribe_with_whisper() {
    if [[ "${WHISPER_ONLY}" == true ]]; then
        info "Using Whisper only (skipping captions)..."
    else
        info "Falling back to Whisper transcription..."
    fi

    # Check if we already have a transcript
    if [[ -f "${TRANSCRIPT_FILE}" ]] && [[ -s "${TRANSCRIPT_FILE}" ]]; then
        ok "Reusing existing transcript: ${TRANSCRIPT_FILE}"
        return 0
    fi

    # Check for whisper tools
    local whisper_cmd=""
    if command -v whisper-cli &>/dev/null; then
        whisper_cmd="whisper-cli"
    elif command -v whisper &>/dev/null; then
        whisper_cmd="whisper"
    else
        error "No Whisper CLI found. Install with: brew install whisper-cpp"
        error "Or use: pip install faster-whisper"
        return 1
    fi

    # Download audio if needed
    local audio_file="${TEMP_DIR}/${VIDEO_ID}.mp3"
    if [[ ! -f "${audio_file}" ]]; then
        info "Downloading audio..."
        yt-dlp \
            -f 'ba[acodec^=mp3]/ba/b' \
            -x \
            --audio-format mp3 \
            --no-warnings \
            -o "${audio_file}" \
            "${YT_URL}"
    fi

    # Check model
    if [[ ! -f "${MODEL_PATH}" ]]; then
        error "Whisper model not found: ${MODEL_PATH}"
        error "Download with: curl -L -o ${MODEL_PATH} 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin'"
        return 1
    fi

    # Transcribe
    info "Transcribing with ${whisper_cmd}..."
    local lrc_output="${TRANSCRIPT_DIR}/${VIDEO_ID}.lrc"

    ${whisper_cmd} \
        -m "${MODEL_PATH}" \
        -l auto \
        "${audio_file}" \
        -olrc \
        -fa \
        -sns \
        --output-file "${lrc_output}" \
        --no-speech-thold 0.4

    # Convert LRC to plain text (strip timestamps)
    sed 's/\[[0-9:]*\.[0-9]*\]//' "${lrc_output}" > "${TRANSCRIPT_FILE}"
    ok "Transcription complete: ${TRANSCRIPT_FILE}"
}

get_transcript() {
    local transcript_content=""

    # Try captions first (unless whisper-only mode)
    if [[ "${WHISPER_ONLY}" != true ]]; then
        if try_captions; then
            # Convert SRT to plain text (remove timestamps, sequence numbers, empty lines)
            grep -v '^[0-9]*$' "${CAPTION_FILE}" | \
                grep -v '^[0-9]\{2\}:[0-9]\{2\}:[0-9]\{2\}' | \
                grep -v '^$' > "${TRANSCRIPT_FILE}"
            transcript_content="${TRANSCRIPT_FILE}"
        elif [[ "${SKIP_WHISPER}" == true ]]; then
            error "No captions found and --skip-whisper is set"
            exit 1
        fi
    fi

    # Fallback to Whisper if no captions
    if [[ ! -f "${TRANSCRIPT_FILE}" ]] || [[ ! -s "${TRANSCRIPT_FILE}" ]]; then
        if [[ "${SKIP_WHISPER}" != true ]]; then
            transcribe_with_whisper
            transcript_content="${TRANSCRIPT_FILE}"
        fi
    fi

    # Verify we have content
    if [[ ! -f "${TRANSCRIPT_FILE}" ]] || [[ ! -s "${TRANSCRIPT_FILE}" ]]; then
        error "Failed to get transcript (no captions, Whisper failed)"
        exit 1
    fi

    local word_count=$(wc -w < "${TRANSCRIPT_FILE}")
    ok "Transcript ready: ${word_count} words"
}

# ─── Step 3: Generate Summary ────────────────────────────────────────────────

generate_summary() {
    info "Generating summary..."

    # Check if we already have a summary
    if [[ -f "${SUMMARY_FILE}" ]] && [[ -s "${SUMMARY_FILE}" ]]; then
        ok "Reusing existing summary: ${SUMMARY_FILE}"
        return 0
    fi

    # Read metadata
    local title="YouTube Video"
    local channel=""
    local description=""
    if [[ -f "${METADATA_FILE}" ]]; then
        title=$(python3 -c "import json; print(json.load(open('${METADATA_FILE}'))['title'])" 2>/dev/null || echo "YouTube Video")
        channel=$(python3 -c "import json; print(json.load(open('${METADATA_FILE}'))['channel'])" 2>/dev/null || echo "")
        description=$(python3 -c "import json; print(json.load(open('${METADATA_FILE}'))['description'])" 2>/dev/null || echo "")
    fi

    # Determine output language
    local output_lang="${LANGUAGE}"
    if [[ "${output_lang}" == "auto" ]]; then
        # Use detected caption language, fallback to English
        if [[ -n "${DETECTED_CAPTION_LANG}" ]]; then
            case "${DETECTED_CAPTION_LANG}" in
                zh-Hant) output_lang="Traditional Chinese" ;;
                zh-Hans) output_lang="Simplified Chinese" ;;
                yue)     output_lang="Cantonese (Traditional Chinese)" ;;
                en)      output_lang="English" ;;
                ja)      output_lang="Japanese" ;;
                ko)      output_lang="Korean" ;;
                fr)      output_lang="French" ;;
                de)      output_lang="German" ;;
                es)      output_lang="Spanish" ;;
                pt)      output_lang="Portuguese" ;;
                ru)      output_lang="Russian" ;;
                ar)      output_lang="Arabic" ;;
                hi)      output_lang="Hindi" ;;
                *)       output_lang="English" ;;
            esac
        else
            output_lang="English"
        fi
    fi

    # Build prompt based on format
    local prompt=""
    case "${FORMAT}" in
        markdown)
            prompt="You are an expert video summarizer. Analyze this YouTube video transcript and provide a structured summary.

Video: ${title}
Channel: ${channel}
$( [[ -n "${description}" ]] && echo "Description: ${description:0:200}" )

Instructions:
1. **Overview**: 1-2 sentence summary of the video's main topic
2. **Key Points**: 5-10 bullet points of the most important information
3. **Timestamps**: Note important moments with approximate timestamps if available
4. **Conclusion**: Brief takeaway or final thoughts

Output in ${output_lang}. Use markdown formatting. Be concise but comprehensive."
            ;;
        html)
            prompt="You are an expert video summarizer. Analyze this YouTube video transcript and provide a structured summary in HTML.

Video: ${title}
Channel: ${channel}
$( [[ -n "${description}" ]] && echo "Description: ${description:0:200}" )

Instructions:
1. Include a title section with the video title
2. Add an overview paragraph
3. List key points as an HTML unordered list
4. Include a timeline section for important moments
5. Add a conclusion section

Output ONLY valid HTML (no markdown, no code blocks). Use semantic HTML5 elements. Style with inline CSS for readability. Output in ${output_lang}."
            ;;
        json)
            prompt="You are an expert video summarizer. Analyze this YouTube video transcript and return a JSON object with the following structure:

{
  \"title\": \"Video title\",
  \"overview\": \"1-2 sentence summary\",
  \"key_points\": [\"point 1\", \"point 2\", ...],
  \"timestamps\": [{\"time\": \"00:00\", \"topic\": \"description\"}],
  \"conclusion\": \"Brief takeaway\"
}

Video: ${title}
Channel: ${channel}

Output ONLY valid JSON. No markdown, no code blocks. Output in ${output_lang}."
            ;;
        *)
            error "Unknown format: ${FORMAT}"
            exit 1
            ;;
    esac

    # Validate LLM config
    if [[ -z "${LLM_API_BASE}" ]]; then
        error "LLM_API_BASE not set. Create .env file with your API config."
        error "Copy .env.example to .env and edit it."
        exit 1
    fi

    if [[ -z "${LLM_MODEL}" ]]; then
        error "LLM_MODEL not set. Create .env file with your API config."
        exit 1
    fi

    ok "Using model: ${LLM_MODEL}"
    info "API: ${LLM_API_BASE}"

    # For long transcripts, chunk and summarize
    local transcript_size=$(wc -c < "${TRANSCRIPT_FILE}")
    if [[ ${transcript_size} -gt 100000 ]]; then
        warn "Transcript is large (${transcript_size} bytes), may take longer..."
    fi

    # Call OpenAI-compatible API directly
    info "Generating summary..."

    # Read transcript
    local transcript
    transcript=$(cat "${TRANSCRIPT_FILE}")

    # Build JSON request using python3 for proper escaping
    local request
    request=$(python3 <<PYEOF
import json

prompt = """${prompt}"""
transcript = """${transcript}"""

messages = [
    {"role": "system", "content": "You are a helpful assistant that summarizes YouTube videos."},
    {"role": "user", "content": prompt + "\n\nTranscript:\n" + transcript}
]

print(json.dumps({"model": "${LLM_MODEL}", "messages": messages}, ensure_ascii=False))
PYEOF
)

    # Call API
    local response
    response=$(curl -s "${LLM_API_BASE}/chat/completions" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer ${LLM_API_KEY:-}" \
        -d "${request}" 2>/dev/null)

    if [[ -z "${response}" ]]; then
        error "LLM API returned empty response"
        error "Check your LLM_API_BASE and LLM_API_KEY in .env"
        exit 1
    fi

    # Extract content from response
    local content
    content=$(echo "${response}" | python3 -c "import sys,json; print(json.load(sys.stdin)['choices'][0]['message']['content'])" 2>/dev/null)

    if [[ -z "${content}" ]]; then
        error "Failed to parse LLM response"
        echo "${response}" | head -20
        exit 1
    fi

    echo "${content}" > "${SUMMARY_FILE}"
    ok "Summary generated: ${SUMMARY_FILE}"
}

# ─── Cleanup ─────────────────────────────────────────────────────────────────

cleanup_temp() {
    if [[ "${CLEANUP}" == true ]]; then
        info "Cleaning up temporary files..."
        rm -rf "${TEMP_DIR}"/*
        rm -f "${CAPTION_FILE}"
        rm -f "${TRANSCRIPT_DIR}/${VIDEO_ID}.lrc"
        ok "Cleanup complete"
    fi
}

# ─── Main ────────────────────────────────────────────────────────────────────

main() {
    echo ""
    echo "╔══════════════════════════════════════════════════════════╗"
    echo "║              YouTube Video Summarizer                   ║"
    echo "╚══════════════════════════════════════════════════════════╝"
    echo ""

    # Step 1: Metadata
    fetch_metadata

    # Step 2: Transcript
    get_transcript

    # Step 3: Summary
    generate_summary

    # Cleanup
    cleanup_temp

    # Output
    echo ""
    ok "Done! Summary saved to: ${SUMMARY_FILE}"
    echo ""

    # Display summary preview
    if [[ "${FORMAT}" == "markdown" ]]; then
        echo "─── Preview ──────────────────────────────────────────────"
        head -30 "${SUMMARY_FILE}"
        echo ""
        echo "─── Full summary: ${SUMMARY_FILE} ─────────────────────────"
    fi
}

main
