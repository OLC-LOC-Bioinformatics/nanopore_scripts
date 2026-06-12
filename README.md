# Dorado basecalling for minion and demultiplexing pipeline

This script runs a two-step Dorado workflow:

1. **Basecalling** from POD5 files
2. **Demultiplexing** into barcode-specific FASTQ files
3. **Renaming** final FASTQ files using sample names from a CSV file

The script is designed to be simple for routine use and can be run from any directory.

---

## Requirements

- Linux environment
- Dorado installed
- A working GPU setup if using:
  - `DEVICE="cuda:all"`
- Bash shell
- Input files:
  - a directory containing `.pod5` files
  - a sample sheet CSV file

---

## Script location

Example script name:

```bash
dorado_standard.sh
```

Make it executable before use:

```bash
chmod +x dorado_standard.sh
```

---

## Input files

### 1. POD5 directory
Provide the path to a folder containing POD5 files.

Example:

```bash
/mnt/raid0/basecall_redo/BDSvtec/20260611_MIN/pod5
```

### 2. Sample sheet CSV
Provide the path to a CSV file with sample names and barcodes.

Example:

```bash
/mnt/raid0/basecall_redo/BDSvtec/20260611_MIN/sample.csv
```

CSV format:

```csv
sample_name,barcode
2026-MIN-0027,RB03
2026-MIN-0028,RB04
```

Notes:
- `sample_name` values should be unique
- barcodes can be written as `RB03` or `RB3`

---

## How to run

Run the script from any directory:

```bash
/path/to/dorado_standard.sh
```

The script will prompt for:

- POD5 directory
- sample-barcode CSV path

Example session:

```text
./dorado_standard.sh

Enter POD5 directory: /mnt/raid0/basecall_redo/BDSvtec/20260611_MIN/pod5
Enter sample-barcode CSV path: /mnt/raid0/basecall_redo/BDSvtec/20260611_MIN/sample.csv
```

Then confirm when prompted:

```text
Continue? [y/N]: y
```

---

## What the script does

The script performs:

### Step 1: Basecalling
Runs Dorado basecaller on the POD5 directory.

### Step 2: Demultiplexing
Runs Dorado demux using the basecalled BAM output.

### Step 3: Rename final files
Finds demultiplexed barcode FASTQ files and renames them using `sample_name` from the CSV.

---

## Output files

Outputs are written to the **same directory as the CSV file**.

Example final files:

```text
2026-MIN-0027.fastq.gz
2026-MIN-0028.fastq.gz
```

Additional files created:

```text
run_summary.txt
basecall_version.txt
dorado_work/
```

---

## Temporary working directory

The script keeps temporary files for inspection in:

```text
<run_directory>/dorado_work
```

This includes:

- `reads.bam`
- demultiplexed output folders
- log files

Example:

```text
/mnt/raid0/basecall_redo/BDSvtec/20260611_MIN/dorado_work
```

---

## Logs

Log files are stored in:

```text
dorado_work/logs/
```

Files include:

- `basecalling.log`
- `demux.log`

These logs are useful for troubleshooting failed or incomplete runs.

---

## Example output

```text
SUCCESS
  /mnt/raid0/basecall_redo/BDSvtec/20260611_MIN/2026-MIN-0027.fastq.gz
  /mnt/raid0/basecall_redo/BDSvtec/20260611_MIN/2026-MIN-0028.fastq.gz

Temporary files kept in: /mnt/raid0/basecall_redo/BDSvtec/20260611_MIN/dorado_work
Summary: /mnt/raid0/basecall_redo/BDSvtec/20260611_MIN/run_summary.txt
Version: /mnt/raid0/basecall_redo/BDSvtec/20260611_MIN/basecall_version.txt
```

---

## Notes

- The script can be run from any directory
- The POD5 directory can be located anywhere
- Final output location is determined by the directory containing the CSV file
- Sample names must be unique
- Final FASTQ output files are gzip-compressed

---

## Troubleshooting

### No POD5 files found
Check that the provided POD5 directory contains `.pod5` files.

### Missing FASTQ output for a barcode
Check:
- barcode values in the CSV
- barcode classification in Dorado output
- demultiplexed files under:

```text
dorado_work/dorado_demux/
```

### Dorado errors
Inspect:

```text
dorado_work/logs/basecalling.log
dorado_work/logs/demux.log
```

---

## Recommended usage

For long runs, save console output to a log file:

```bash
./dorado_standard.sh | tee dorado_run_console.log
```
