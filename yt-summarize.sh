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
#   -p, --summary-style <s>   Summary style: dense (default) or balanced
#   -s, --skip-whisper        Skip Whisper, use captions only
#   -w, --whisper-only        Use Whisper only, skip captions
#   -c, --cleanup             Clean up temporary files after processing
#   -r, --retry-captions      Retry caption extraction with multiple languages
#   -u, --ultra-low-request   Reduce yt-dlp metadata/caption requests further (may miss some metadata)
#   -h, --help                Show this help message
#
# Examples:
#   ./yt-summarize.sh https://www.youtube.com/watch?v=dQw4w9WgXcQ
#   ./yt-summarize.sh dQw4w9WgXcQ -o ./summaries -f markdown
#   ./yt-summarize.sh dQw4w9WgXcQ --summary-style balanced
#   ./yt-summarize.sh https://youtu.be/XXX --skip-whisper
#   ./yt-summarize.sh https://youtube.com/shorts/XXX --whisper-only
#   ./yt-summarize.sh https://youtu.be/XXX --ultra-low-request --skip-whisper

set -euo pipefail

# ─── Configuration ───────────────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
METADATA_SUMMARY_SCRIPT="${SCRIPT_DIR}/scripts/metadata_summary.py"
WRITE_METADATA_SCRIPT="${SCRIPT_DIR}/scripts/write_metadata.py"
PROMPT_METADATA_SCRIPT="${SCRIPT_DIR}/scripts/prompt_metadata.py"
BUILD_LLM_REQUEST_SCRIPT="${SCRIPT_DIR}/scripts/build_llm_request.py"
JSON_GET_SCRIPT="${SCRIPT_DIR}/scripts/json_get.py"
DEFAULT_MODEL_FALLBACK="${SCRIPT_DIR}/models/whisper-large-v3-cantonese.bf16.bin"
DEFAULT_OUTPUT="${SCRIPT_DIR}/output"
DEFAULT_FORMAT="markdown"
DEFAULT_LANGUAGE="auto"
DEFAULT_SUMMARY_STYLE="dense"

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

# Whisper model path (override with .env)
DEFAULT_MODEL="${WHISPER_MODEL_PATH:-${DEFAULT_MODEL_FALLBACK}}"

# Whisper binary path (override with .env)
DEFAULT_WHISPER_BINARY="${WHISPER_BINARY_PATH:-}"

# Caption language preference (override with .env)
CAPTION_LANGUAGES="${CAPTION_LANGS:-yue,zh-Hant,zh-Hans,en}"

# Reduce YouTube extractor fan-out for metadata/captions without touching audio reliability.
YT_DLP_YOUTUBE_LIGHT_EXTRACTOR_ARGS="${YT_DLP_YOUTUBE_LIGHT_EXTRACTOR_ARGS:-youtube:skip=hls,dash}"
YT_DLP_YOUTUBE_ULTRA_LIGHT_EXTRACTOR_ARGS="${YT_DLP_YOUTUBE_ULTRA_LIGHT_EXTRACTOR_ARGS:-youtube:skip=hls,dash;player_skip=initial_data}"

# Keep yt-dlp extraction conservative: one-video scope and no noisy output.
YT_DLP_BASE_ARGS=(--no-warnings --no-playlist)

# Detected caption language (set during caption extraction)
DETECTED_CAPTION_LANG=""

yt_dlp_run() {
    command yt-dlp "${YT_DLP_BASE_ARGS[@]}" "$@"
}

yt_dlp_light_run() {
    local extractor_args="${YT_DLP_YOUTUBE_LIGHT_EXTRACTOR_ARGS}"
    if [[ "${ULTRA_LOW_REQUEST}" == true ]]; then
        extractor_args="${YT_DLP_YOUTUBE_ULTRA_LIGHT_EXTRACTOR_ARGS}"
    fi

    if [[ -n "${extractor_args}" ]]; then
        command yt-dlp "${YT_DLP_BASE_ARGS[@]}" --extractor-args "${extractor_args}" "$@"
    else
        command yt-dlp "${YT_DLP_BASE_ARGS[@]}" "$@"
    fi
}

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
    head -32 "$0" | grep '^#' | sed 's/^# \?//'
    exit 0
}

# ─── Argument Parsing ────────────────────────────────────────────────────────

MODEL_PATH="${DEFAULT_MODEL}"
OUTPUT_DIR="${DEFAULT_OUTPUT}"
FORMAT="${DEFAULT_FORMAT}"
LANGUAGE="${DEFAULT_LANGUAGE}"
SUMMARY_STYLE="${DEFAULT_SUMMARY_STYLE}"
SKIP_WHISPER=false
WHISPER_ONLY=false
CLEANUP=false
RETRY_CAPTIONS=false
ULTRA_LOW_REQUEST=false
YT_URL=""

while [[ $# -gt 0 ]]; do
    case $1 in
        -h|--help) show_help ;;
        -m|--model) MODEL_PATH="$2"; shift ;;
        -o|--output) OUTPUT_DIR="$2"; shift ;;
        -f|--format) FORMAT="$2"; shift ;;
        -l|--language) LANGUAGE="$2"; shift ;;
        -p|--summary-style) SUMMARY_STYLE="$2"; shift ;;
        -s|--skip-whisper) SKIP_WHISPER=true ;;
        -w|--whisper-only) WHISPER_ONLY=true ;;
        -c|--cleanup) CLEANUP=true ;;
        -r|--retry-captions) RETRY_CAPTIONS=true ;;
        -u|--ultra-low-request) ULTRA_LOW_REQUEST=true ;;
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

    local title="Unknown Title"
    local channel="Unknown Channel"
    local duration="Unknown"
    local metadata_summary=""

    if [[ -f "${METADATA_FILE}" ]] && [[ -s "${METADATA_FILE}" ]]; then
        metadata_summary=$(python3 "${METADATA_SUMMARY_SCRIPT}" "${METADATA_FILE}" 2>/dev/null || true)
        if [[ -n "${metadata_summary}" ]]; then
            IFS=$'\t' read -r title channel duration <<<"${metadata_summary}"
        fi
        ok "Reusing existing metadata: ${METADATA_FILE}"
        ok "Title: ${title}"
        ok "Channel: ${channel}"
        ok "Duration: ${duration}"
        return 0
    fi

    if command -v yt-dlp &>/dev/null; then
        local raw_metadata_file="${TEMP_DIR}/${VIDEO_ID}.metadata.raw.json"
        if yt_dlp_light_run --skip-download --dump-single-json "${YT_URL}" >"${raw_metadata_file}" 2>/dev/null; then
            metadata_summary=$(python3 "${WRITE_METADATA_SCRIPT}" "${METADATA_FILE}" "${raw_metadata_file}" "${VIDEO_ID}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" 2>/dev/null || true)
            rm -f "${raw_metadata_file}"
            if [[ -n "${metadata_summary}" ]]; then
                IFS=$'\t' read -r title channel duration <<<"${metadata_summary}"
            fi
            ok "Title: ${title}"
            ok "Channel: ${channel}"
            ok "Duration: ${duration}"
        else
            rm -f "${raw_metadata_file}"
            warn "yt-dlp metadata fetch failed, skipping metadata file"
        fi
    else
        warn "yt-dlp not found, skipping metadata fetch"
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
    yt_dlp_light_run \
        --skip-download \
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
    local whisper_cmd="${DEFAULT_WHISPER_BINARY}"
    if [[ -n "${whisper_cmd}" ]]; then
        if [[ ! -x "${whisper_cmd}" ]]; then
            error "Configured Whisper binary is not executable: ${whisper_cmd}"
            return 1
        fi
    elif command -v whisper-cli &>/dev/null; then
        whisper_cmd="whisper-cli"
    elif command -v whisper &>/dev/null; then
        whisper_cmd="whisper"
    else
        error "No Whisper CLI found. Install with: brew install whisper-cpp"
        error "Or set WHISPER_BINARY_PATH in .env"
        error "Or use: pip install faster-whisper"
        return 1
    fi

    # Download audio if needed
    local audio_file="${TEMP_DIR}/${VIDEO_ID}.mp3"
    if [[ ! -f "${audio_file}" ]]; then
        info "Downloading audio..."
        yt_dlp_run \
            -f 'ba[acodec^=mp3]/ba/b' \
            -x \
            --audio-format mp3 \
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
    local lrc_output_base="${TRANSCRIPT_DIR}/${VIDEO_ID}"
    local lrc_output="${lrc_output_base}.lrc"

    ${whisper_cmd} \
        -m "${MODEL_PATH}" \
        -l auto \
        "${audio_file}" \
        -olrc \
        -fa \
        -sns \
        --output-file "${lrc_output_base}" \
        --no-speech-thold 0.4

    if [[ ! -f "${lrc_output}" ]] && [[ -f "${lrc_output}.lrc" ]]; then
        mv "${lrc_output}.lrc" "${lrc_output}"
    fi

    if [[ ! -f "${lrc_output}" ]]; then
        error "Whisper did not produce expected LRC output: ${lrc_output}"
        return 1
    fi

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
        local prompt_metadata_file="${TEMP_DIR}/${VIDEO_ID}.prompt-metadata.json"
        if python3 "${PROMPT_METADATA_SCRIPT}" "${METADATA_FILE}" "${prompt_metadata_file}" 2>/dev/null; then
            title=$(python3 "${JSON_GET_SCRIPT}" "${prompt_metadata_file}" title 2>/dev/null || echo "YouTube Video")
            channel=$(python3 "${JSON_GET_SCRIPT}" "${prompt_metadata_file}" channel 2>/dev/null || echo "")
            description=$(python3 "${JSON_GET_SCRIPT}" "${prompt_metadata_file}" description 2>/dev/null || echo "")
        fi
        rm -f "${prompt_metadata_file}"
    fi

    map_output_language() {
        local lang_code="$1"
        case "${lang_code}" in
            zh-Hant) echo "Traditional Chinese" ;;
            zh-Hans) echo "Simplified Chinese" ;;
            yue)     echo "Traditional Hong Kong Chinese / Cantonese" ;;
            en)      echo "English" ;;
            ja)      echo "Japanese" ;;
            ko)      echo "Korean" ;;
            fr)      echo "French" ;;
            de)      echo "German" ;;
            es)      echo "Spanish" ;;
            pt)      echo "Portuguese" ;;
            ru)      echo "Russian" ;;
            ar)      echo "Arabic" ;;
            hi)      echo "Hindi" ;;
            *)       echo "" ;;
        esac
    }

    # Determine output language
    local output_lang="${LANGUAGE}"
    if [[ "${output_lang}" == "auto" ]]; then
        output_lang=""

        # Prefer configured summary language order, then detected caption language, then English.
        local preferred_lang="${CAPTION_LANGUAGES%%,*}"
        output_lang="$(map_output_language "${preferred_lang}")"

        if [[ -z "${output_lang}" ]] && [[ -n "${DETECTED_CAPTION_LANG}" ]]; then
            output_lang="$(map_output_language "${DETECTED_CAPTION_LANG}")"
        fi

        if [[ -z "${output_lang}" ]]; then
            output_lang="English"
        fi
    fi

    info "Summary output language: ${output_lang}"

    # Build prompt based on format
    local prompt=""
    case "${FORMAT}" in
        markdown)
            if [[ "${SUMMARY_STYLE}" == "balanced" ]]; then
                prompt="You are an expert analyst creating clear, high-signal notes from a YouTube transcript.

Video: ${title}
Channel: ${channel}
$( [[ -n "${description}" ]] && echo "Description: ${description:0:200}" )

Instructions:
1. Focus on the most important ideas, arguments, examples, and conclusions.
2. Keep the summary structured and easy to scan.
3. Use markdown headings for major sections and bullets for key supporting details.
4. Include timestamps when they are clearly available in the transcript. Do not invent timestamps.
5. Explain technical terms and acronyms briefly when they matter for understanding.
6. Include major examples, notable quotes, important tradeoffs, and resources mentioned.
7. Avoid filler, repetition, and overly minor details unless they materially change the meaning.

Required output structure:
1. Title
2. Overview
3. Main Sections
4. Key Takeaways: 8-12 bullets
5. Glossary

Quality bar:
- Be accurate, specific, and readable.
- Prefer clarity and signal density over maximum verbosity.
- Stay faithful to the transcript and do not invent facts.
- The entire answer must be written in ${output_lang}.
- Do not default to English.
- Translate headings, explanations, summaries, and takeaways into ${output_lang}.
- Keep original-language quotes only when useful, and add brief explanation in ${output_lang} when needed.

Output in ${output_lang}. Use markdown formatting."
            else
                prompt="You are an expert analyst creating detailed study notes from a YouTube transcript. Read the full transcript carefully and do not skip important points.

Video: ${title}
Channel: ${channel}
$( [[ -n "${description}" ]] && echo "Description: ${description:0:200}" )

Instructions:
1. Cover the full content, not just the headline ideas. Do not omit important supporting arguments, examples, caveats, comparisons, or conclusions.
2. Use a hierarchical markdown outline.
3. Use major section headings for the main topics.
4. Use subheadings for subtopics when helpful.
5. Under each section, include bullet points with the concrete details discussed.
6. If timestamps are present in the transcript, include them before the relevant section or bullet. If timestamps are not available, do not invent them.
7. When technical terms, jargon, or acronyms appear, explain them in simple language.
8. Record examples, analogies, metaphors, and why they were used.
9. Include notable direct quotes verbatim when they are memorable, important, or clarify the speaker's intent.
10. If the transcript clearly references diagrams, slides, on-screen text, demos, or visuals, describe only what can be inferred from the transcript. Do not hallucinate unseen visual details.
11. List books, papers, tools, websites, frameworks, or other resources mentioned.
12. Preserve nuance: include disagreements, uncertainty, assumptions, tradeoffs, limitations, and action items.
13. If code, formulas, commands, or structured procedures are discussed, capture them clearly in code blocks or bullets.

Required output structure:
1. Title
2. Detailed Notes
3. High-Level Summary: one strong paragraph
4. Key Takeaways: 10-15 bullets
5. Glossary: technical terms and definitions

Quality bar:
- Be insightful, specific, and information-dense.
- Prefer completeness over brevity.
- Stay faithful to the transcript and do not invent facts.
- If a point seems repetitive but adds nuance, keep the nuance instead of collapsing everything into one vague bullet.
- The entire answer must be written in ${output_lang}.
- Do not default to English.
- Translate headings, explanations, summaries, and takeaways into ${output_lang}.
- Keep original-language quotes only when useful, and add brief explanation in ${output_lang} when needed.

Output in ${output_lang}. Use markdown formatting."
            fi
            ;;
        html)
            if [[ "${SUMMARY_STYLE}" == "balanced" ]]; then
                prompt="You are an expert analyst creating clear, high-signal notes from a YouTube transcript.

Video: ${title}
Channel: ${channel}
$( [[ -n "${description}" ]] && echo "Description: ${description:0:200}" )

Instructions:
1. Focus on the most important ideas, arguments, examples, and conclusions.
2. Organize the output as clean HTML with sections and lists.
3. Include timestamps only when they are clearly available in the transcript.
4. Explain important technical terms briefly.
5. Include major examples, notable quotes, tradeoffs, and resources mentioned.
6. Avoid filler, repetition, and overly minor details unless they materially change the meaning.

Required output structure:
1. Title
2. Overview
3. Main Sections
4. Key Takeaways
5. Glossary

Language rules:
- The entire answer must be written in ${output_lang}.
- Do not default to English.
- Translate headings, explanations, summaries, and takeaways into ${output_lang}.

Output ONLY valid HTML. No markdown, no code blocks outside HTML. Use semantic HTML5 elements. Style with inline CSS for readability. Output in ${output_lang}."
            else
                prompt="You are an expert analyst creating detailed study notes from a YouTube transcript. Read the full transcript carefully and do not skip important points.

Video: ${title}
Channel: ${channel}
$( [[ -n "${description}" ]] && echo "Description: ${description:0:200}" )

Instructions:
1. Cover the full content, not just the headline ideas. Do not omit important supporting arguments, examples, caveats, comparisons, or conclusions.
2. Organize the output as a hierarchical HTML document with clear sections and subsections.
3. Use headings for major topics and subtopics.
4. Use lists for detailed points, definitions, examples, resources, and takeaways.
5. If timestamps are present in the transcript, include them before the relevant section or list item. If timestamps are not available, do not invent them.
6. Explain technical terms and acronyms in simple language.
7. Include notable direct quotes when useful.
8. If visuals are referenced in the transcript, describe only what can be reasonably inferred from the transcript.
9. Capture code, commands, formulas, and procedures clearly using semantic HTML.

Required output structure:
1. Title
2. Detailed Notes
3. High-Level Summary
4. Key Takeaways
5. Glossary

Language rules:
- The entire answer must be written in ${output_lang}.
- Do not default to English.
- Translate headings, explanations, summaries, and takeaways into ${output_lang}.

Output ONLY valid HTML. No markdown, no code blocks outside HTML. Use semantic HTML5 elements. Style with inline CSS for readability. Output in ${output_lang}."
            fi
            ;;
        json)
            if [[ "${SUMMARY_STYLE}" == "balanced" ]]; then
                prompt="You are an expert analyst creating clear, high-signal notes from a YouTube transcript.

Return a JSON object with the following structure:

{
  \"title\": \"Video title\",
  \"overview\": \"Short overview paragraph\",
  \"sections\": [
    {
      \"section\": \"Major topic\",
      \"timestamp\": \"HH:MM:SS or empty string\",
      \"points\": [\"Important point\", \"Important point\"]
    }
  ],
  \"key_takeaways\": [\"takeaway 1\", \"takeaway 2\"],
  \"glossary\": [{\"term\": \"term\", \"definition\": \"definition\"}],
  \"resources\": [\"resource 1\", \"resource 2\"]
}

Video: ${title}
Channel: ${channel}

Rules:
- Focus on the most important ideas, arguments, examples, and conclusions.
- Include timestamps only when available in the transcript.
- Explain important technical terms clearly.
- Include notable quotes, tradeoffs, and resources when present.
- Avoid filler, repetition, and low-value minor details.
- Stay faithful to the transcript and do not invent facts.
- All string values must be written in ${output_lang} unless they are direct quotes, proper nouns, or titles that should remain in the original language.

Output ONLY valid JSON. No markdown, no code blocks. Output in ${output_lang}."
            else
                prompt="You are an expert analyst creating detailed study notes from a YouTube transcript. Read the full transcript carefully and do not skip important points.

Return a JSON object with the following structure:

{
  \"title\": \"Video title\",
  \"detailed_notes\": [
    {
      \"section\": \"Major topic\",
      \"timestamp\": \"HH:MM:SS or empty string\",
      \"summary\": \"Section summary\",
      \"subtopics\": [
        {
          \"title\": \"Subtopic\",
          \"timestamp\": \"HH:MM:SS or empty string\",
          \"points\": [\"Detailed point\", \"Detailed point\"]
        }
      ]
    }
  ],
  \"high_level_summary\": \"One strong paragraph\",
  \"key_takeaways\": [\"takeaway 1\", \"takeaway 2\"],
  \"glossary\": [{\"term\": \"term\", \"definition\": \"definition\"}],
  \"resources\": [\"resource 1\", \"resource 2\"]
}

Video: ${title}
Channel: ${channel}

Rules:
- Cover the full transcript, not just the headline ideas.
- Do not omit important supporting arguments, examples, caveats, comparisons, or conclusions.
- If timestamps are not available in the transcript, use an empty string instead of inventing them.
- Explain technical terms and acronyms clearly.
- Include notable quotes, examples, analogies, commands, formulas, and resources when present.
- Stay faithful to the transcript and do not invent facts.
- All string values must be written in ${output_lang} unless they are direct quotes, proper nouns, or titles that should remain in the original language.

Output ONLY valid JSON. No markdown, no code blocks. Output in ${output_lang}."
            fi
            ;;
        *)
            error "Unknown format: ${FORMAT}"
            exit 1
            ;;
    esac

    if [[ "${SUMMARY_STYLE}" != "dense" ]] && [[ "${SUMMARY_STYLE}" != "balanced" ]]; then
        error "Unknown summary style: ${SUMMARY_STYLE}"
        error "Use: dense or balanced"
        exit 1
    fi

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

    # Build JSON request using python3 for proper escaping without passing large data via argv/env.
    local prompt_file="${TEMP_DIR}/${VIDEO_ID}.llm-prompt.txt"
    local request_file="${TEMP_DIR}/${VIDEO_ID}.llm-request.json"
    printf '%s' "${prompt}" > "${prompt_file}"
    python3 "${BUILD_LLM_REQUEST_SCRIPT}" "${prompt_file}" "${TRANSCRIPT_FILE}" "${request_file}" "${LLM_MODEL}"

    # Call API
    local response
    response=$(curl -s "${LLM_API_BASE}/chat/completions" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer ${LLM_API_KEY:-}" \
        --data-binary "@${request_file}" 2>/dev/null)
    rm -f "${prompt_file}"
    rm -f "${request_file}"

    if [[ -z "${response}" ]]; then
        error "LLM API returned empty response"
        error "Check your LLM_API_BASE and LLM_API_KEY in .env"
        exit 1
    fi

    # Extract content from response
    local content
    content=$(printf '%s' "${response}" | python3 "${JSON_GET_SCRIPT}" - choices.0.message.content 2>/dev/null)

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
