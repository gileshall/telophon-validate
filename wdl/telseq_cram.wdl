version 1.0

# Nakao's CRAM-reading TelSeq (github.com/tetnakao/telseq_cram) over a
# manifest of CRAMs. It reads each CRAM directly, counts every record, and
# reports one row per sample. The defaults are the published All of Us
# settings: -k 10 -r 151.

workflow TelseqCram {
  input {
    # sample_id, cram, crai columns, in that order, with a header.
    File manifest
    File ref_fasta
    File ref_fasta_fai
    Int k = 10
    Int read_length = 151
    String telseq_cram_docker = "us-central1-docker.pkg.dev/broad-dsde-methods/telophon/telseq_cram:c3e0af8-dirty"
    Int cpu = 4
    Int preemptible = 2
  }

  Array[Array[String]] rows = read_tsv(manifest)
  scatter (i in range(length(rows) - 1)) {
    call TelseqCramSample {
      input:
        header = rows[0],
        sample_id = rows[i + 1][0],
        cram = rows[i + 1][1],
        ref_fasta = ref_fasta,
        ref_fasta_fai = ref_fasta_fai,
        k = k,
        read_length = read_length,
        docker = telseq_cram_docker,
        cpu = cpu,
        preemptible = preemptible
    }
  }

  output {
    Array[File] results = TelseqCramSample.result
  }
}

task TelseqCramSample {
  input {
    Array[String] header
    String sample_id
    File cram
    File ref_fasta
    File ref_fasta_fai
    Int k
    Int read_length
    String docker
    Int cpu
    Int preemptible
  }

  Int disk_gb = ceil(size(cram, "GB") + size(ref_fasta, "GB")) + 20

  command <<<
    set -euo pipefail
    if [ "~{sep="," header}" != "sample_id,cram,crai" ]; then
      echo "manifest header must be sample_id, cram, crai; got ~{sep="," header}" >&2
      exit 1
    fi
    # The FASTA index must sit next to the FASTA. The input must end in
    # .cram to be read as CRAM.
    ln -s "~{ref_fasta}" ref.fa
    ln -s "~{ref_fasta_fai}" ref.fa.fai
    ln -s "~{cram}" "~{sample_id}.cram"
    # -o, because this TelSeq also prints progress lines to stdout.
    telseq -k ~{k} -r ~{read_length} -p ~{cpu} -g ref.fa \
      -o "~{sample_id}.k~{k}.r~{read_length}.tsv" "~{sample_id}.cram"
    [ -s "~{sample_id}.k~{k}.r~{read_length}.tsv" ]
  >>>

  output {
    File result = "~{sample_id}.k~{k}.r~{read_length}.tsv"
  }

  runtime {
    docker: docker
    cpu: cpu
    memory: "8 GB"
    disks: "local-disk ~{disk_gb} SSD"
    preemptible: preemptible
  }
}
