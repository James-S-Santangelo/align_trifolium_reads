#!/bin/bash
# FASTQs of the DG and SG F2 crosses (Olsen et al. 2021 GBS; PRJNA740343,
# PRJNA740324) for this pipeline, from the public SRA bucket on AWS.
#
#   conda env create -f workflow/envs/sra.yaml -n sra
#   conda activate sra
#   bash workflow/scripts/download_f2_gbs.sh <fastq_dir> [jobs] [sample sheet]
#
# Writes {sample}_1.fastq.gz / {sample}_2.fastq.gz, the names the pipeline
# looks for. Only https://sra-pub-run-odp.s3.amazonaws.com has to pass the
# firewall. The runs were submitted as BAMs on an older assembly (TrR.v5) with
# unmapped reads kept, so all reads come back. Restarting skips finished
# samples; a sample is finished once its read number matches read_pairs in the
# sheet. Each job uses 2 threads and up to ~20 GB of scratch in fastq_dir.
set -euo pipefail

if [ "$#" -lt 1 ]; then
    sed -n '2,8p' "$0"
    exit 1
fi
mkdir -p "$1"
OUT=$(cd "$1" && pwd)   # absolute: fetch() changes directory
export OUT
JOBS=${2:-4}
SHEET=${3:-$(dirname "$0")/../../resources/f2_gbs_samples.tsv}

fetch() {
    set -euo pipefail
    sample=$1 run=$2 pairs=$3
    [ -e "$OUT/${sample}_2.fastq.gz" ] && return 0
    tmp=$(mktemp -d "$OUT/.tmp_${sample}_XXXXXX")
    trap 'rm -rf "$tmp"' EXIT
    curl -fsS --retry 5 --retry-all-errors -o "$tmp/$run" \
        "https://sra-pub-run-odp.s3.amazonaws.com/sra/$run/$run"
    (cd "$tmp" && fasterq-dump -q --split-3 -e 2 -t "$tmp" -O "$tmp" "./$run")
    for r in 1 2; do
        n=$(($(wc -l <"$tmp/${run}_$r.fastq") / 4))
        if [ "$n" -ne "$pairs" ]; then
            echo "FAILED $sample ($run): $n reads in R$r, expected $pairs" >&2
            exit 1
        fi
        pigz -p 2 "$tmp/${run}_$r.fastq"
    done
    mv "$tmp/${run}_1.fastq.gz" "$OUT/${sample}_1.fastq.gz"
    mv "$tmp/${run}_2.fastq.gz" "$OUT/${sample}_2.fastq.gz"
    echo "$sample ($run): $pairs read pairs"
}
export -f fetch

awk -F'\t' 'NR == 1 { for (i = 1; i <= NF; i++) c[$i] = i; next }
            { print $c["sample"], $c["run"], $c["read_pairs"] }' "$SHEET" \
    | xargs -P "$JOBS" -L 1 bash -c 'fetch "$@"' _ \
    || echo "Some samples failed (see above); run the same command again to retry them" >&2
n=$(find "$OUT" -maxdepth 1 -name '*_2.fastq.gz' | wc -l)
echo "$n of $(($(wc -l <"$SHEET") - 1)) samples in $OUT"
[ "$n" -eq "$(($(wc -l <"$SHEET") - 1))" ]
