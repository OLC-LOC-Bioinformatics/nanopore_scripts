#!/usr/bin/env bash
# Usage: dorado_multi.sh [-y] [PARENT_DIR CSV_FILE KIT_NAME]
# Each immediate subdirectory of PARENT_DIR with .pod5 files (searched recursively)
# is basecalled independently. Demuxed FASTQs are merged by sample according to
# the CSV header sample_name,barcode.
# Without arguments, the script prompts for the parent directory, CSV and kit name.

set -Eeuo pipefail
trap 'echo "[ERROR] Failed at line $LINENO with exit code $?" >&2' ERR

SECONDS=0

DORADO_PATH="/home/mathum/dorado-2.0.0-linux-x64/bin/dorado"
KIT_NAME="${KIT_NAME:-}"
DEVICE="cuda:all"
MODEL="sup"

log() {
    echo "[$(date '+%F %T')] $*"
}

prompt_nonempty() {
    local value=""
    while [[ -z "$value" ]]; do
        read -r -p "$1" value
        value="$(echo "$value" | xargs)"
        [[ -n "$value" ]] || echo "Value cannot be empty." >&2
    done
    printf '%s\n' "$value"
}

barcode_to_standard() {
    local barcode="${1^^}" number
    if [[ "$barcode" =~ ^[A-Z]*([0-9]+)$ ]]; then
        number="${BASH_REMATCH[1]}"
        printf "barcode%02d" "$((10#$number))"
    else
        echo "INVALID"
    fi
}

process_unit() {
    local pod5_dir="$1" name="$2"
    local unit_dir="$WORK_DIR/$name"
    local demux_dir="$unit_dir/demux"
    local bam="$unit_dir/reads.bam"

    rm -rf "$unit_dir"
    mkdir -p "$demux_dir"

    log "[$name] Basecalling (preset: $MODEL)..."
    "$DORADO_PATH" basecaller \
        --recursive \
        --device "$DEVICE" \
        "$MODEL" \
        "$pod5_dir" \
        --kit-name "$KIT_NAME" \
        > "$bam.tmp" 2> "$unit_dir/basecalling.log"
    mv "$bam.tmp" "$bam"

    local model
    model="$(grep -Eo 'dna_[[:alnum:]_.-]+@[[:alnum:].-]+' "$unit_dir/basecalling.log" | head -n 1 || true)"
    [[ -n "$model" ]] || model="unknown (see $unit_dir/basecalling.log)"
    log "[$name] Selected Dorado model: $model"

    log "[$name] Demultiplexing..."
    "$DORADO_PATH" demux \
        --emit-fastq \
        --no-classify \
        --output-dir "$demux_dir" \
        "$bam" \
        2> "$unit_dir/demux.log"

    if [[ -z "$(find "$demux_dir" -type f -name '*.fastq*' -print -quit)" ]]; then
        echo "[$name] No FASTQ produced by demux" >&2
        return 1
    fi

    rm -f "$bam"
    {
        echo "Dorado version: $DORADO_VERSION"
        echo "Model preset: $MODEL"
        echo "Selected model: $model"
        echo "Kit name: $KIT_NAME"
        echo "Device: $DEVICE"
        echo "POD5 directory: $pod5_dir"
        echo "Date: $(date)"
    } > "$unit_dir/basecall_info.txt"
    touch "$unit_dir/.done"
    log "[$name] Done"
}

echo "==== Dorado multi-directory pipeline ===="
echo

ASSUME_YES=0
POSITIONAL=()

while (($#)); do
    case "$1" in
        -y|--yes)
            ASSUME_YES=1
            ;;
        -h|--help)
            echo "Usage: $0 [-y] [PARENT_DIR CSV_FILE KIT_NAME]"
            echo "PARENT_DIR contains the POD5 subdirectories to process."
            echo "CSV header: sample_name,barcode"
            echo "Barcodes may be NB10, RB10, BC10, barcode10 or 10."
            exit 0
            ;;
        --)
            shift
            POSITIONAL+=("$@")
            break
            ;;
        -*)
            echo "Unknown option: $1" >&2
            exit 2
            ;;
        *)
            POSITIONAL+=("$1")
            ;;
    esac
    shift
done

if (( ${#POSITIONAL[@]} == 3 )); then
    PARENTS=("${POSITIONAL[0]}")
    MAP_FILE="${POSITIONAL[1]}"
    KIT_NAME="${POSITIONAL[2]}"
elif (( ${#POSITIONAL[@]} == 0 )); then
    PARENTS=("$(prompt_nonempty 'Enter parent directory containing POD5 subdirectories: ')")

    read -r -p "Enter sample-barcode CSV path [sample.csv]: " MAP_FILE
    MAP_FILE="$(echo "${MAP_FILE:-sample.csv}" | xargs)"

    if [[ -z "$KIT_NAME" ]]; then
        read -r -p "Enter kit name [SQK-RBK114-96]: " KIT_NAME
        KIT_NAME="$(echo "${KIT_NAME:-SQK-RBK114-96}" | xargs)"
    fi
else
    echo "Usage: $0 [-y] [PARENT_DIR CSV_FILE KIT_NAME]" >&2
    exit 2
fi

[[ -f "$MAP_FILE" ]] || { echo "Invalid CSV file: $MAP_FILE" >&2; exit 1; }
[[ -x "$DORADO_PATH" ]] || { echo "Dorado not executable: $DORADO_PATH" >&2; exit 1; }

MAP_FILE="$(realpath "$MAP_FILE")"
BASE_DIR="$(dirname "$MAP_FILE")"
WORK_DIR="$BASE_DIR/dorado_work"
DORADO_VERSION="$("$DORADO_PATH" --version 2>&1 || echo unknown)"

declare -A SEEN=()
UNIT_DIRS=()
UNIT_NAMES=()

add_unit() {
    local dir="$1" name="$2"
    name="${name//[^A-Za-z0-9._-]/_}"

    [[ -z "${SEEN[$name]:-}" ]] || {
        echo "Error: duplicate unit name '$name' ($dir and ${SEEN[$name]})" >&2
        exit 1
    }

    SEEN[$name]="$dir"
    UNIT_DIRS+=("$dir")
    UNIT_NAMES+=("$name")
    echo "  $name  <-  $dir"
}

echo "Directories to process:"
for parent in "${PARENTS[@]}"; do
    [[ -d "$parent" ]] || { echo "Invalid directory: $parent" >&2; exit 1; }
    parent="$(realpath "$parent")"

    if [[ -n "$(find "$parent" -maxdepth 1 -type f -iname '*.pod5' -print -quit)" ]]; then
        add_unit "$parent" "$(basename "$parent")_top"
    fi

    while IFS= read -r -d '' sub; do
        if [[ -n "$(find "$sub" -type f -iname '*.pod5' -print -quit)" ]]; then
            add_unit "$sub" "$(basename "$sub")"
        else
            echo "  (skipping $sub: no POD5 files)"
        fi
    done < <(find "$parent" -mindepth 1 -maxdepth 1 -type d -print0 | sort -z)
done

(( ${#UNIT_DIRS[@]} > 0 )) || { echo "No POD5 files found." >&2; exit 1; }

echo
echo "CSV map        : $MAP_FILE"
echo "Final output   : $BASE_DIR/<sample>.fastq.gz"
echo "Work directory : $WORK_DIR"
echo "Kit            : $KIT_NAME"
echo "Model preset   : $MODEL"
echo "Device         : $DEVICE"
echo "Dorado version : $DORADO_VERSION"
echo

if (( ! ASSUME_YES )); then
    read -r -p "Continue? [y/N]: " confirm
    [[ "$confirm" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 0; }
fi

mkdir -p "$WORK_DIR"
FAILED=()

for i in "${!UNIT_DIRS[@]}"; do
    name="${UNIT_NAMES[$i]}"

    if [[ -e "$WORK_DIR/$name/.done" ]]; then
        log "[$name] Already done, skipping"
        continue
    fi

    if ! ( trap - ERR; process_unit "${UNIT_DIRS[$i]}" "$name" ); then
        echo "[ERROR] Failed: ${UNIT_DIRS[$i]} (see $WORK_DIR/$name/*.log)" >&2
        FAILED+=("$name")
    fi
done

if (( ${#FAILED[@]} > 0 )); then
    echo
    echo "Failed directories (merge skipped; fix and rerun to resume):" >&2
    printf '  %s\n' "${FAILED[@]}" >&2
    exit 1
fi

log "Renaming/merging barcode FASTQs to sample names..."
CREATED=()

while IFS=, read -r sample_name barcode; do
    sample_name="$(echo "${sample_name//$'\r'/}" | xargs)"
    barcode="$(echo "${barcode//$'\r'/}" | xargs)"

    [[ "$sample_name" == "sample_name" || -z "$sample_name" ]] && continue
    [[ -n "$barcode" ]] || { echo "Skipping $sample_name: empty barcode" >&2; continue; }

    barcode_name="$(barcode_to_standard "$barcode")"
    [[ "$barcode_name" != "INVALID" ]] || { echo "Invalid barcode: $barcode" >&2; continue; }

    dst="$BASE_DIR/$(echo "$sample_name" | tr ' /' '__').fastq.gz"

    mapfile -t files < <(
        find "$WORK_DIR" -type f \
            \( -name "*.fastq.gz" -o -name "*.fastq" \) \
            -path "*/demux/*/fastq_pass/${barcode_name}/*" \
            -o -type f \
            \( -name "*.fastq.gz" -o -name "*.fastq" \) \
            -path "*/demux/fastq_pass/${barcode_name}/*" |
            sort
    )

    if (( ${#files[@]} == 0 )); then
        echo "Warning: no FASTQ found for ${barcode_name} (${sample_name})" >&2
        continue
    fi

    for f in "${files[@]}"; do
        if [[ "$f" == *.gz ]]; then
            cat "$f"
        else
            gzip -c "$f"
        fi
    done > "$dst.tmp"

    mv "$dst.tmp" "$dst"
    log "Created: $dst (${#files[@]} files merged)"
    CREATED+=("$dst")
done < "$MAP_FILE"

{
    echo "Run summary"
    echo "==========="
    echo "CSV map: $MAP_FILE"
    echo "Dorado version: $DORADO_VERSION"
    echo "Model preset: $MODEL"
    echo "Kit: $KIT_NAME"
    echo "Device: $DEVICE"
    echo "Elapsed seconds: $SECONDS"
    echo
    echo "Directories processed:"
    for i in "${!UNIT_DIRS[@]}"; do
        echo "  ${UNIT_NAMES[$i]}  <-  ${UNIT_DIRS[$i]}"
        if [[ -f "$WORK_DIR/${UNIT_NAMES[$i]}/basecall_info.txt" ]]; then
            sed -n 's/^Selected model: /    Selected model: /p' \
                "$WORK_DIR/${UNIT_NAMES[$i]}/basecall_info.txt"
        fi
    done
    echo
    echo "Files created:"
    printf '  %s\n' "${CREATED[@]}"
} > "$BASE_DIR/run_summary.txt"

echo
echo "SUCCESS: ${#CREATED[@]} sample FASTQs created"
echo "Summary: $BASE_DIR/run_summary.txt"
echo "Elapsed time: $SECONDS seconds"
