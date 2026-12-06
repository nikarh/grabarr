#!/usr/bin/env bash
# Release builds of grabarr (with the frontend embedded), each also in a tarball with the example config, the README
# and the licenses, in out/; the same binaries for the two images in image/. grabarr is built twice: linked against
# glibc for the default image and the -linux-gnu release file (it needs glibc 2.31 or later: Debian 11, Ubuntu 20.04),
# and static (musl) for the -musl image and the -linux-musl release file. The musl build has mimalloc in place of
# musl's allocator, which is slow and keeps the memory the server frees.
#
#   scripts/package.sh [x86_64|aarch64]
#
# Needs zig and cargo-zigbuild (mise run package installs them) and a built frontend (web/dist).
set -euo pipefail
arch=${1:-x86_64}
case "${arch}" in
  x86_64 | aarch64) ;;
  *) echo "unknown architecture: ${arch}" >&2 && exit 2 ;;
esac
cd "$(dirname "$0")/.."
[[ -f web/dist/index.html ]] || { echo "web/dist is missing: mise run web:build" >&2; exit 1; }
glibc=2.31
musl=${arch}-unknown-linux-musl
gnu=${arch}-unknown-linux-gnu
rustup target add "${musl}" "${gnu}" >/dev/null
cargo zigbuild --locked --release --target "${musl}"
# The suffix sets the oldest glibc the binary runs with.
cargo zigbuild --locked --release --target "${gnu}.${glibc}"

version=$(cargo pkgid | sed 's/.*[#@]//')${GRABARR_VERSION_SUFFIX:-}
rm -rf out image target/package
mkdir -p out image
for libc in gnu musl; do
  binary=target/${arch}-unknown-linux-${libc}/release/grabarr
  if [[ "${arch}" == "$(uname -m)" ]]; then
    reported=$("${binary}" --version | awk '{print $2}')
    [[ "${reported}" == "${version}" ]] || { echo "${binary} is ${reported}, expected ${version}" >&2; exit 1; }
  fi
  name=grabarr-${arch}-linux-${libc}
  cp "${binary}" "out/${name}"
  stage=target/package/${libc}/grabarr
  mkdir -p "${stage}"
  cp "${binary}" config.example.toml README.md LICENSE-MIT LICENSE-APACHE "${stage}/"
  tar -czf "out/${name}.tar.gz" -C "target/package/${libc}" grabarr
  # The images' binaries: not release files.
  cp "${binary}" "image/grabarr-${arch}-${libc}"
done
ls -l out image
