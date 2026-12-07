# Stock TelSeq 0.0.2 built from its tagged source, plus samtools (TelSeq
# reads BAM only), for validation.
#   docker build -f docker/telseq.Dockerfile -t telseq .   (or docker/publish.sh)
FROM debian:bookworm-slim AS build
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       ca-certificates curl build-essential autoconf automake libbamtools-dev zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*
RUN curl -fsSL -o /telseq.tar.gz https://github.com/zd1/telseq/archive/refs/tags/v0.0.2.tar.gz \
    && echo "aac2477f0d01390d1603afe09cadf0f7ba0fb8864c579289dcbe363ca9bbfa1a  /telseq.tar.gz" | sha256sum -c - \
    && tar xzf /telseq.tar.gz -C / \
    && cd /telseq-0.0.2/src \
    && ./autogen.sh && ./configure --with-bamtools=/usr && make

FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends libbamtools2.5.2 samtools \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /telseq-0.0.2/src/Telseq/telseq /usr/local/bin/telseq
# Smoke test: linked libraries resolve and one unmapped read with 10 TTAGGG
# is counted, twice, as stock TelSeq processes the last record twice.
RUN ! ldd /usr/local/bin/telseq | grep "not found" \
    && printf '@HD\tVN:1.6\nr1\t4\t*\t0\t0\t*\t*\t0\t0\t%s\t*\n' "$(printf 'TTAGGG%.0s' $(seq 10))" \
       | samtools view -b -o /tmp/smoke.bam - \
    && telseq /tmp/smoke.bam | awk -F'\t' '$1 == "UNKNOWN" && $4 == 2 && $18 == 2 { ok = 1 } END { exit !ok }' \
    && rm /tmp/smoke.bam
