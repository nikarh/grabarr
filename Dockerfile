# syntax=docker/dockerfile:1

# VARIANT=gnu (the default): grabarr linked against glibc, with glibc's loader and the libraries it needs, the CA
# certificates, and nothing else. VARIANT=musl: the static musl binary and the CA certificates, with mimalloc in place
# of musl's allocator (which is slow and keeps the memory the server frees).
ARG VARIANT=gnu

# The frontend is the same for every architecture: build it once, natively.
FROM --platform=$BUILDPLATFORM node:26.13.1-alpine AS web
WORKDIR /src/web
COPY web/package.json web/package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci --no-audit --no-fund
COPY web/ ./
RUN npm run build

# The files every variant has: the CA certificates, /config, and /data. /data is the database directory: a new named
# volume mounted there copies its mode (1777), so it is writable whichever user the container runs as.
FROM --platform=$BUILDPLATFORM alpine:3.24 AS files
RUN apk add --no-cache ca-certificates \
    && mkdir -p /rootfs/etc/ssl/certs /rootfs/config \
    && cp /etc/ssl/certs/ca-certificates.crt /rootfs/etc/ssl/certs/ \
    && mkdir -m 1777 /rootfs/data

# A static musl binary, built natively for each target platform, with mimalloc in place of musl's allocator.
FROM rust:1.100.1-alpine AS build-musl
RUN apk add --no-cache musl-dev gcc
WORKDIR /src
COPY Cargo.toml Cargo.lock build.rs ./
COPY .cargo .cargo
COPY .sqlx .sqlx
COPY migrations migrations
COPY src src
COPY --from=web /src/web/dist web/dist
# Appended to the version (`--version`), e.g. -dev.205+abc1234 for a build of main (commits up to it, and the commit).
ARG GRABARR_VERSION_SUFFIX=""
RUN --mount=type=cache,target=/usr/local/cargo/registry \
    --mount=type=cache,target=/src/target,id=target-musl \
    set -eux; \
    cargo build --locked --release; \
    mkdir -p /rootfs; \
    cp target/release/grabarr /rootfs/grabarr

# Linked against Debian's glibc, built natively for each target platform; the libraries it needs go along, at the
# paths its loader looks in.
FROM rust:1.100.1-slim-trixie AS build-gnu
RUN apt-get update && apt-get install -y --no-install-recommends gcc libc6-dev \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY Cargo.toml Cargo.lock build.rs ./
COPY .cargo .cargo
COPY .sqlx .sqlx
COPY migrations migrations
COPY src src
COPY --from=web /src/web/dist web/dist
ARG GRABARR_VERSION_SUFFIX=""
RUN --mount=type=cache,target=/usr/local/cargo/registry \
    --mount=type=cache,target=/src/target,id=target-gnu \
    set -eux; \
    cargo build --locked --release; \
    mkdir -p /rootfs; \
    cp target/release/grabarr /rootfs/grabarr; \
    for lib in $(ldd /rootfs/grabarr | awk '$2 == "=>" {print $3} $1 ~ /^\// {print $1}'); do \
      cp -L --parents "$lib" /rootfs/; \
    done; \
    chroot /rootfs /grabarr --version

# Copying the directories' contents keeps the mode of /data, which copying the directory itself would not.
FROM scratch AS musl
COPY --from=build-musl /rootfs/ /

FROM scratch AS gnu
COPY --from=build-gnu /rootfs/ /

FROM ${VARIANT}
COPY --from=files /rootfs/ /
# nobody:nogroup. Any other uid:gid works too (`user:` in compose).
LABEL org.opencontainers.image.source="https://github.com/nikarh/grabarr" \
      org.opencontainers.image.description="Search Prowlarr, grab to qBittorrent, watch the downloads" \
      org.opencontainers.image.licenses="MIT OR Apache-2.0"
USER 65534:65534
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s CMD ["/grabarr", "healthcheck"]
ENTRYPOINT ["/grabarr"]
