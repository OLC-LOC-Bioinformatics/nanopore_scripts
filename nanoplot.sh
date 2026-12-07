mkdir -p nanoplot_results

for f in /mnt/nas2/raw_sequence_data/nanopore/20261029_MIN/*.fastq.gz; do

    sample=$(basename "$f" .fastq.gz)

    echo "Processing $sample"

    NanoPlot \
        --fastq "$f" \
        --outdir "nanoplot_results/$sample" \
        --prefix "${sample}_NanoPlot" \
        --threads 8 \
        --N50 \
        --title "$sample"

done
