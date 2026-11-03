#!/usr/bin/env bash

set -Eeuo pipefail
trap 'echo "[ERROR] Failed at line $LINENO with exit code $?" >&2' ERR

SECONDS=0

DORADO_PATH="/home/mathum/dorado-2.0.0-linux-x64/bin/dorado"
DEVICE="cuda:all"
MODEL="sup"

log() {
    echo "[$(date '+%F %T')] $*"
}

prompt_nonempty() {
    local prompt="$1"
    local value=""
    while [[ -z "$value" ]]; do
        read -r -p "$prompt" value
        value="$(echo "$value" | xargs)"
        [[ -n "$value" ]] || echo "Value cannot be empty."
    done
    printf '%s\n' "$value"
}

# Universal barcode converter - handles NB, RB, BC, or any prefix with numbers
barcode_to_standard() {
    local barcode="$1"
    barcode="${barcode^^}"  # Convert to uppercase
    
    # Extract the numeric part from any barcode format (NB10, RB10, BC10, 10, etc.)
    if [[ "$barcode" =~ ^[A-Z]*0*([0-9]+)$ ]]; then
        printf "barcode%02d" "${BASH_REMATCH[1]}"
    else
        echo "INVALID"
    fi
}

# Display usage information
usage() {
    cat << EOF
Usage: $0 [POD5_DIR] [CSV_FILE] [KIT_NAME]

Interactive mode (prompts for input):
    $0

Command-line mode (non-interactive):
    $0 /path/to/pod5 /path/to/sample.csv "SQK-NBD114-96"

Examples:
    $0
    $0 /data/pod5 /data/sample.csv "SQK-NBD114-96"
    $0 /data/pod5 /data/sample.csv "SQK-RBK114-24"

Barcode formats supported: NB10, RB10, BC10, 10, 010, etc.
EOF
    exit 0
}

# Parse command-line arguments or use interactive prompts
if [[ "${1:-}" == "--help" ]] || [[ "${1:-}" == "-h" ]]; then
    usage
fi

if [[ $# -eq 3 ]]; then
    # Command-line mode
    POD5_DIR="$1"
    MAP_FILE="$2"
    KIT_NAME="$3"
else
    # Interactive mode
    echo "==== Dorado pipeline ===="
    echo
    POD5_DIR="$(prompt_nonempty 'Enter POD5 directory: ')"
    MAP_FILE="$(prompt_nonempty 'Enter sample-barcode CSV path: ')"
    KIT_NAME="$(prompt_nonempty 'Enter kit name (e.g., SQK-NBD114-96 or SQK-RBK114-24): ')"
fi

[[ -d "$POD5_DIR" ]] || { echo "Invalid POD5 directory: $POD5_DIR" >&2; exit 1; }
[[ -f "$MAP_FILE" ]] || { echo "Invalid CSV file: $MAP_FILE" >&2; exit 1; }
[[ -x "$DORADO_PATH" ]] || { echo "Dorado not executable: $DORADO_PATH" >&2; exit 1; }

POD5_DIR="$(realpath "$POD5_DIR")"
MAP_FILE="$(realpath "$MAP_FILE")"
BASE_DIR="$(dirname "$MAP_FILE")"

echo "Using POD5 directory: $POD5_DIR"
echo "Using CSV file: $MAP_FILE"

shopt -s nullglob nocaseglob
pod5_files=("$POD5_DIR"/*.pod5)
shopt -u nocaseglob

if (( ${#pod5_files[@]} == 0 )); then
    echo "Error: no POD5 files found in $POD5_DIR" >&2
    exit 1
fi

echo "Found ${#pod5_files[@]} POD5 files."

WORK_DIR="$BASE_DIR/dorado_work"
DEMUX_DIR="$WORK_DIR/dorado_demux"
LOG_DIR="$WORK_DIR/logs"
FINAL_DIR="$BASE_DIR"

mkdir -p "$WORK_DIR" "$DEMUX_DIR" "$LOG_DIR"

READS_BAM="$WORK_DIR/reads.bam"
SUMMARY_FILE="$BASE_DIR/run_summary.txt"
VERSION_FILE="$BASE_DIR/basecall_version.txt"

DORADO_VERSION="$("$DORADO_PATH" --version 2>/dev/null || echo unknown)"

echo
echo "POD5 directory : $POD5_DIR"
echo "CSV map        : $MAP_FILE"
echo "Run directory  : $BASE_DIR"
echo "Kit            : $KIT_NAME"
echo "Model          : $MODEL"
echo "Device         : $DEVICE"
echo "Dorado version : $DORADO_VERSION"
echo

read -r -p "Continue? [y/N]: " confirm
[[ "$confirm" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 0; }

log "Running basecaller..."
"$DORADO_PATH" basecaller \
    --device "$DEVICE" \
    "$MODEL" \
    "$POD5_DIR" \
    --kit-name "$KIT_NAME" \
    > "$READS_BAM" 2> "$LOG_DIR/basecalling.log"

log "Running demultiplexing..."
"$DORADO_PATH" demux \
    --emit-fastq \
    --no-classify \
    --output-dir "$DEMUX_DIR" \
    "$READS_BAM" \
    2> "$LOG_DIR/demux.log"

echo "Barcode directories found:"
find "$DEMUX_DIR" -type d -path "*/fastq_pass/barcode*" | sort | sed 's/^/  /' || true

declare -a CREATED_FILES=()

log "Collecting barcode FASTQs into run directory..."
while IFS=, read -r sample_name barcode; do
    [[ "$sample_name" == "sample_name" ]] && continue

    sample_name="${sample_name//$'\r'/}"
    barcode="${barcode//$'\r'/}"

    sample_name="$(echo "$sample_name" | xargs)"
    barcode="$(echo "$barcode" | xargs)"

    [[ -n "$sample_name" ]] || continue
    [[ -n "$barcode" ]] || { echo "Skipping $sample_name: empty barcode" >&2; continue; }

    barcode_name="$(barcode_to_standard "$barcode")"
    [[ "$barcode_name" != "INVALID" ]] || { echo "Invalid barcode: $barcode" >&2; continue; }

    safe_sample_name="$(echo "$sample_name" | tr ' /' '__')"
    dst="$FINAL_DIR/${safe_sample_name}.fastq.gz"

    if [[ -e "$dst" ]]; then
        echo "Error: output already exists: $dst" >&2
        exit 1
    fi

    mapfile -t fastq_files < <(find "$DEMUX_DIR" -type f \( -name "*.fastq.gz" -o -name "*.fastq" \) -path "*/fastq_pass/${barcode_name}/*" | sort)

    if (( ${#fastq_files[@]} == 0 )); then
        echo "Warning: no FASTQ found for ${barcode_name}" >&2
        continue
    elif (( ${#fastq_files[@]} == 1 )); then
        src="${fastq_files[0]}"
        if [[ "$src" == *.fastq.gz ]]; then
            cp "$src" "$dst"
        else
            gzip -c "$src" > "$dst"
        fi
        log "Created: $dst"
    else
        log "Multiple FASTQ files found for ${barcode_name}; merging into $dst"
        tmp_merged="$(mktemp)"
        for f in "${fastq_files[@]}"; do
            if [[ "$f" == *.fastq.gz ]]; then
                zcat "$f" >> "$tmp_merged"
            else
                cat "$f" >> "$tmp_merged"
            fi
        done
        gzip -c "$tmp_merged" > "$dst"
        rm -f "$tmp_merged"
        log "Created: $dst"
    fi

    CREATED_FILES+=("$dst")
done < "$MAP_FILE"

{
    echo "Dorado version: $DORADO_VERSION"
    echo "Model: $MODEL"
    echo "Modelname: dna_r10.4.1_e8.2_400bps_sup@v5.2.0"
    echo "Kit name: $KIT_NAME"
    echo "Device: $DEVICE"
    echo "Date: $(date)"
} > "$VERSION_FILE"

{
    echo "Run summary"
    echo "==========="
    echo "POD5 directory: $POD5_DIR"
    echo "CSV map: $MAP_FILE"
    echo "Run directory: $BASE_DIR"
    echo "Dorado version: $DORADO_VERSION"
    echo "Model: $MODEL"
    echo "Modelname: dna_r10.4.1_e8.2_400bps_sup@v5.2.0"
    echo "Kit: $KIT_NAME"
    echo "Device: $DEVICE"
    echo "Elapsed seconds: $SECONDS"
    echo
    echo "Files created:"
    for f in "${CREATED_FILES[@]}"; do
        echo "  $f"
    done
} > "$SUMMARY_FILE"

echo
echo "SUCCESS"
for f in "${CREATED_FILES[@]}"; do
    echo "  $f"
done
echo
echo "Temporary files kept in: $WORK_DIR"
echo "Summary: $SUMMARY_FILE"
echo "Version: $VERSION_FILE"
echo "Elapsed time: $SECONDS seconds"
