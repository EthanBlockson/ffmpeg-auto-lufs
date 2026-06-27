bash <<'MASTER_AUDIO'
set -Eeuo pipefail

TARGET_I="-14"
TARGET_LRA="11"
TARGET_TP="-1.0"

for cmd in ffmpeg python3; do
    command -v "$cmd" >/dev/null 2>&1 || {
        echo "[ERROR] Command not found: $cmd"
        echo "You must install FFmpeg and Python 3."
        exit 1
    }
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INPUT_DIR="${SCRIPT_DIR}/input"
OUTPUT_DIR="${SCRIPT_DIR}/output"

if [[ ! -d "$INPUT_DIR" ]]; then
    echo "[ERROR] Input directory does not exist: $INPUT_DIR"
    exit 1
fi

mkdir -p "$OUTPUT_DIR"

shopt -s nullglob
FILES=("$INPUT_DIR"/*)

if [ ${#FILES[@]} -eq 0 ]; then
    echo "No files found inside: $INPUT_DIR"
    exit 0
fi

for INPUT in "${FILES[@]}"; do
    [[ -f "$INPUT" && -s "$INPUT" ]] || continue

    FILE="$(basename -- "$INPUT")"
    STEM="${FILE%.*}"
    
    OUT="${OUTPUT_DIR}/${STEM}.wav"
    MEASURE_LOG="${OUTPUT_DIR}/${STEM}_loudnorm_measure.log"
    VERIFY_LOG="${OUTPUT_DIR}/${STEM}_master_verify.log"

    echo
    echo "============================================================"
    echo "AUDIO MASTERING — EBU R128"
    echo "============================================================"
    echo "Source: $INPUT"
    echo "Result: $OUT"
    echo "Target: ${TARGET_I} LUFS / True Peak ${TARGET_TP} dBTP"
    echo

    echo "========== PASS 1/2 — LOUDNESS ANALYSIS =========="

    ffmpeg \
        -hide_banner \
        -nostdin \
        -stats \
        -y \
        -i "$INPUT" \
        -af "loudnorm=I=${TARGET_I}:LRA=${TARGET_LRA}:TP=${TARGET_TP}:print_format=json" \
        -f null \
        - \
        2> >(tee "$MEASURE_LOG" >&2)

    LOUDNORM_FILTER="$(
    python3 - "$MEASURE_LOG" "$TARGET_I" "$TARGET_LRA" "$TARGET_TP" <<'PYTHON'
import json
import re
import sys
from pathlib import Path

log_path = Path(sys.argv[1])
target_i = sys.argv[2]
target_lra = sys.argv[3]
target_tp = sys.argv[4]

text = log_path.read_text(encoding="utf-8", errors="replace")

blocks = re.findall(
    r"\{\s*\"input_i\".*?\}",
    text,
    flags=re.DOTALL,
)

if not blocks:
    print("ERROR", file=sys.stderr)
    sys.exit(1)

data = json.loads(blocks[-1])

needed = (
    "input_i",
    "input_lra",
    "input_tp",
    "input_thresh",
    "target_offset",
)

missing = [key for key in needed if key not in data]

if missing:
    print("ERROR", file=sys.stderr)
    sys.exit(1)

print(
    "loudnorm="
    f"I={target_i}:"
    f"LRA={target_lra}:"
    f"TP={target_tp}:"
    f"measured_I={data['input_i']}:"
    f"measured_LRA={data['input_lra']}:"
    f"measured_TP={data['input_tp']}:"
    f"measured_thresh={data['input_thresh']}:"
    f"offset={data['target_offset']}:"
    "linear=true:"
    "print_format=summary"
)
PYTHON
)"

    if [ "$LOUDNORM_FILTER" = "" ]; then
        echo "[ERROR] Failed to parse loudnorm data for $FILE"
        continue
    fi

    echo
    echo "========== PASS 2/2 — MASTERING =========="
    echo "$LOUDNORM_FILTER"

    ffmpeg \
        -hide_banner \
        -nostdin \
        -y \
        -stats \
        -i "$INPUT" \
        -af "$LOUDNORM_FILTER" \
        -c:a pcm_s24le \
        "$OUT"

    [[ -s "$OUT" ]] || {
        echo "[ERROR] Master WAV was not created for $FILE"
        continue
    }

    echo
    echo "========== READY MASTER VERIFICATION =========="

    ffmpeg \
        -hide_banner \
        -nostdin \
        -y \
        -i "$OUT" \
        -af "loudnorm=I=${TARGET_I}:LRA=${TARGET_LRA}:TP=${TARGET_TP}:print_format=summary" \
        -f null \
        - \
        2> >(tee "$VERIFY_LOG" >&2)

    rm -f "$MEASURE_LOG" "$VERIFY_LOG"
done

echo
echo "============================================================"
echo "ALL FILES PROCESSED"
echo "============================================================"
MASTER_AUDIO