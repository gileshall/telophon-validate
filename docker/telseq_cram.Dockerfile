# Nakao's CRAM-reading TelSeq (github.com/tetnakao/telseq_cram) built from a
# pinned commit against htslib 1.18, as its own Dockerfile does.
#   docker build -f docker/telseq_cram.Dockerfile -t telseq_cram .   (or docker/publish.sh)
#
# The build stage runs on the builder's own architecture and cross-compiles
# when the target differs, so an arm64 machine can produce the amd64 image
# without compiling under emulation.
FROM --platform=$BUILDPLATFORM debian:bookworm-slim AS build
ARG TARGETARCH
RUN set -eu; \
    dpkg --add-architecture "$TARGETARCH"; \
    apt-get update; \
    if [ "$(dpkg --print-architecture)" != "$TARGETARCH" ]; then cross="crossbuild-essential-$TARGETARCH"; else cross=""; fi; \
    apt-get install -y --no-install-recommends \
      ca-certificates curl bzip2 build-essential $cross autoconf automake pkg-config libsparsehash-dev \
      "libbz2-dev:$TARGETARCH" "libcurl4-openssl-dev:$TARGETARCH" "liblzma-dev:$TARGETARCH" \
      "libssl-dev:$TARGETARCH" "zlib1g-dev:$TARGETARCH"; \
    rm -rf /var/lib/apt/lists/*; \
    dpkg-architecture -a "$TARGETARCH" -qDEB_HOST_GNU_TYPE > /triple
RUN curl -fsSL -o /htslib.tar.bz2 https://github.com/samtools/htslib/releases/download/1.18/htslib-1.18.tar.bz2 \
    && echo "f1ab53a593a2320a1bfadf4ef915dae784006c5b5c922c8a8174d7530a9af18f  /htslib.tar.bz2" | sha256sum -c - \
    && mkdir /deps && tar xjf /htslib.tar.bz2 -C /deps \
    && cd /deps/htslib-1.18 \
    && ./configure --host="$(cat /triple)" --prefix=/usr/local \
    && make -j"$(nproc)" && make install
ARG TELSEQ_CRAM_COMMIT=166ca2fa420b48ecb35c544e0ec724f9c4ff9b2e
RUN curl -fsSL -o /telseq.tar.gz "https://github.com/tetnakao/telseq_cram/archive/${TELSEQ_CRAM_COMMIT}.tar.gz" \
    && echo "4bc4851fa307c064457c349e94cd9350bb6682eb4bb33b8a2b0ca79a621bb987  /telseq.tar.gz" | sha256sum -c - \
    && tar xzf /telseq.tar.gz -C / \
    && cd "/telseq_cram-${TELSEQ_CRAM_COMMIT}/src" \
    && ./autogen.sh \
    && PKG_CONFIG_PATH="/usr/local/lib/pkgconfig:/usr/lib/$(cat /triple)/pkgconfig" ./configure --host="$(cat /triple)" \
         --prefix=/usr/local --with-htslib=/usr/local \
         CPPFLAGS=-I/usr/local/include LDFLAGS=-L/usr/local/lib \
    && make -j"$(nproc)" && make install

FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       ca-certificates libbz2-1.0 libcurl4 liblzma5 libssl3 libstdc++6 zlib1g \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /usr/local/bin/telseq /usr/local/bin/telseq
COPY --from=build /usr/local/lib/libhts.so* /usr/local/lib/
RUN ldconfig && ! ldd /usr/local/bin/telseq | grep "not found" && telseq --version
