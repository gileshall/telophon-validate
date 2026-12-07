version 1.0

# Stock TelSeq 0.0.2 over a manifest of CRAMs. TelSeq reads BAM only, so each
# CRAM is converted first. Each sample is run at -r 100 and -r 150 with -k 7,
# read groups merged.

workflow Telseq {
  input {
    # sample_id, cram, crai columns, in that order, with a header.
    File manifest
    File ref_fasta
    File ref_fasta_fai
    String telseq_docker = "us-central1-docker.pkg.dev/broad-dsde-methods/telophon/telseq:c3e0af8-dirty"
    Int cpu = 8
    Int preemptible = 2
  }

  Array[Array[String]] rows = read_tsv(manifest)
  scatter (i in range(length(rows) - 1)) {
    call StockTelseq {
      input:
        header = rows[0],
        sample_id = rows[i + 1][0],
        cram = rows[i + 1][1],
        ref_fasta = ref_fasta,
        ref_fasta_fai = ref_fasta_fai,
        docker = telseq_docker,
        cpu = cpu,
        preemptible = preemptible
    }
  }

  output {
    Array[File] results = flatten(StockTelseq.outputs)
  }
}

task StockTelseq {
  input {
    Array[String] header
    String sample_id
    File cram
    File ref_fasta
    File ref_fasta_fai
    String docker
    Int cpu
    Int preemptible
  }

  Int disk_gb = ceil(size(cram, "GB") * 3.5 + size(ref_fasta, "GB")) + 30

  command <<<
    set -euo pipefail
    if [ "~{sep="," header}" != "sample_id,cram,crai" ]; then
      echo "manifest header must be sample_id, cram, crai; got ~{sep="," header}" >&2
      exit 1
    fi
    ln -s "~{ref_fasta}" ref.fa
    ln -s "~{ref_fasta_fai}" ref.fa.fai
    samtools view -@ ~{cpu} -b -T ref.fa -o in.bam "~{cram}"
    telseq -m -k 7 -r 100 in.bam > "~{sample_id}.r100.tsv" &
    p100=$!
    telseq -m -k 7 -r 150 in.bam > "~{sample_id}.r150.tsv" &
    p150=$!
    wait "$p100"
    wait "$p150"
  >>>

  output {
    Array[File] outputs = ["~{sample_id}.r100.tsv", "~{sample_id}.r150.tsv"]
  }

  runtime {
    docker: docker
    cpu: cpu
    memory: "8 GB"
    disks: "local-disk ~{disk_gb} SSD"
    preemptible: preemptible
  }
}
