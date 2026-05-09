#!/usr/bin/env bash
#
# Download Whisper models for yt-summarizer
#
# Usage: ./download-model.sh <model-name>
#
# Available models:
#   standard    - whisper-large-v3-turbo (best general purpose)
#   cantonese   - Cantonese fine-tuned model
#   distil      - distil-large-v3 (fastest, 95% quality)
#   tiny        - whisper-tiny (smallest, ~50MB)
#   small       - whisper-small (~244MB)
#   medium      - whisper-medium (~466MB)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODEL_DIR="${SCRIPT_DIR}/models"
mkdir -p "${MODEL_DIR}"

# Model definitions: name -> (display_name, url, filename)
declare -A MODEL_NAMES MODEL_URLS MODEL_FILES

MODEL_NAMES[standard]="whisper-large-v3-turbo"
MODEL_URLS[standard]="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin"
MODEL_FILES[standard]="ggml-large-v3-turbo.bin"

MODEL_NAMES[cantonese]="Cantonese fine-tuned (large-v3)"
MODEL_URLS[cantonese]="https://huggingface.co/kiuckhuang/whisper-large-v3-cantonese-ggml/resolve/main/whisper-large-v3-cantonese.bf16.bin"
MODEL_FILES[cantonese]="whisper-large-v3-cantonese.bf16.bin"

MODEL_NAMES[distil]="Distil-Whisper large-v3"
MODEL_URLS[distil]="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-distil-large-v3.bin"
MODEL_FILES[distil]="ggml-distil-large-v3.bin"

MODEL_NAMES[tiny]="Whisper tiny"
MODEL_URLS[tiny]="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin"
MODEL_FILES[tiny]="ggml-tiny.bin"

MODEL_NAMES[small]="Whisper small"
MODEL_URLS[small]="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin"
MODEL_FILES[small]="ggml-small.bin"

MODEL_NAMES[medium]="Whisper medium"
MODEL_URLS[medium]="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium.bin"
MODEL_FILES[medium]="ggml-medium.bin"

# Show help if no argument or help requested
if [[ $# -eq 0 ]] || [[ "$1" == "-h" ]] || [[ "$1" == "--help" ]]; then
    echo "Usage: $0 <model-name>"
    echo ""
    echo "Available models:"
    for key in "${!MODEL_NAMES[@]}"; do
        echo "  ${key:10} - ${MODEL_NAMES[$key]}"
    done
    echo ""
    echo "Examples:"
    echo "  $0 standard    # General purpose"
    echo "  $0 cantonese   # Cantonese videos"
    echo "  $0 distil      # Fastest (95% quality)"
    exit 0
fi

MODEL_KEY="$1"

# Check if model exists
if [[ -z "${MODEL_URLS[${MODEL_KEY}]+x}" ]]; then
    echo "Unknown model: ${MODEL_KEY}"
    echo "Available: ${!MODEL_NAMES[*]}"
    exit 1
fi

MODEL_NAME="${MODEL_NAMES[${MODEL_KEY}]}"
MODEL_URL="${MODEL_URLS[${MODEL_KEY}]}"
MODEL_FILE="${MODEL_FILES[${MODEL_KEY}]}"
MODEL_PATH="${MODEL_DIR}/${MODEL_FILE}"

# Check if already downloaded
if [[ -f "${MODEL_PATH}" ]]; then
    echo "Model already exists: ${MODEL_PATH}"
    echo "Remove it first to re-download."
    exit 0
fi

# Download
echo "Downloading ${MODEL_NAME}..."
echo "URL: ${MODEL_URL}"
echo "Destination: ${MODEL_PATH}"
echo ""

curl -L --progress-bar -o "${MODEL_PATH}" "${MODEL_URL}"

# Verify
if [[ -f "${MODEL_PATH}" ]]; then
    SIZE=$(du -h "${MODEL_PATH}" | cut -f1)
    echo ""
    echo "✓ Download complete: ${MODEL_PATH} (${SIZE})"
else
    echo "✗ Download failed"
    exit 1
fi
