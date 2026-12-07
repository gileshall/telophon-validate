version 1.0

# Validation of telophon against stock TelSeq. For each sample in the
# manifest, stock TelSeq runs on a full BAM conversion at -r 100 and -r 150;
# telophon runs targeted and with --full. The comparison checks that the full
# scan reproduces stock TelSeq -r 100 exactly and reports how the targeted
# estimate tracks stock TelSeq overall and per center and pipeline version.
# Choose samples spanning every center and pipeline version.

import "https://raw.githubusercontent.com/gileshall/telophon/a45a0b79f4a2326a57ab27c328da3a5139efe80a/wdl/telophon.wdl" as telophon
import "telseq.wdl" as telseq

workflow TelseqValidation {
  input {
    # sample_id, cram, crai columns, in that order, with a header.
    File manifest
    # sample_id plus center and pipeline_version (and any other columns).
    File metadata
    String results_prefix

    File ref_fasta
    File ref_fasta_fai
    File targets_bed
    # From `telophon band-table` on ref_fasta.
    File band_table
    String read_length = "auto"
    String? user_project

    String docker = "us-central1-docker.pkg.dev/broad-dsde-methods/telophon/telophon:0.1.0-a45a0b7-dirty"
    String telseq_docker = "us-central1-docker.pkg.dev/broad-dsde-methods/telophon/telseq:c3e0af8-dirty"
    String compare_docker = "us-central1-docker.pkg.dev/broad-dsde-methods/telophon/compare:c3e0af8-dirty"
    Int shard_size = 25
    Int telseq_cpu = 8
    Int preemptible = 2
  }

  call telophon.SplitManifest {
    input:
      manifest = manifest,
      shard_size = shard_size,
      docker = docker
  }

  scatter (shard in SplitManifest.shards) {
    call telophon.ScanShard as Targeted {
      input:
        manifest = shard,
        results_prefix = sub(results_prefix, "/+$", "") + "/targeted",
        ref_fasta = ref_fasta,
        ref_fasta_fai = ref_fasta_fai,
        targets_bed = targets_bed,
        band_table = band_table,
        background_fraction = 0.01,
        ks = "7",
        read_length = read_length,
        user_project = user_project,
        allow_failed_samples = false,
        docker = docker,
        cpu = 16,
        memory_gb = 32,
        samples_in_flight = 16,
        max_requests = 128,
        preemptible = preemptible,
        max_retries = 1
    }
    call telophon.ScanShard as Full {
      input:
        manifest = shard,
        results_prefix = sub(results_prefix, "/+$", "") + "/full",
        ref_fasta = ref_fasta,
        ref_fasta_fai = ref_fasta_fai,
        targets_bed = targets_bed,
        band_table = band_table,
        background_fraction = 0.01,
        full = true,
        ks = "7",
        read_length = read_length,
        user_project = user_project,
        allow_failed_samples = false,
        docker = docker,
        cpu = 32,
        memory_gb = 64,
        samples_in_flight = 2,
        max_requests = 128,
        preemptible = preemptible,
        max_retries = 1
    }
  }

  Array[Array[String]] rows = read_tsv(manifest)
  scatter (i in range(length(rows) - 1)) {
    call telseq.StockTelseq {
      input:
        header = rows[0],
        sample_id = rows[i + 1][0],
        cram = rows[i + 1][1],
        ref_fasta = ref_fasta,
        ref_fasta_fai = ref_fasta_fai,
        docker = telseq_docker,
        cpu = telseq_cpu,
        preemptible = preemptible
    }
  }

  call Compare {
    input:
      stock = flatten(StockTelseq.outputs),
      targeted = flatten(Targeted.tables),
      full = flatten(Full.tables),
      metadata = metadata,
      docker = compare_docker
  }

  output {
    File report = Compare.report
    File table = Compare.table
    Array[File] figures = Compare.figures
  }
}

task Compare {
  input {
    Array[File] stock
    Array[File] targeted
    Array[File] full
    File metadata
    String docker
  }

  command <<<
    set -euo pipefail
    mkdir stock targeted full
    while read -r f; do ln -s "$f" stock/; done < "~{write_lines(stock)}"
    while read -r f; do ln -s "$f" targeted/; done < "~{write_lines(targeted)}"
    while read -r f; do ln -s "$f" full/; done < "~{write_lines(full)}"
    python3 /opt/telophon-validate/tools/compare_telseq.py \
      --stock stock --targeted targeted --full full \
      --metadata "~{metadata}" --out validation
  >>>

  output {
    File report = "validation/VALIDATION.md"
    File table = "validation/validation_table.tsv"
    Array[File] figures = glob("validation/*.png")
  }

  runtime {
    docker: docker
    cpu: 2
    memory: "8 GB"
    disks: "local-disk 20 HDD"
    preemptible: 0
  }
}
