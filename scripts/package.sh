#!/usr/bin/env bash
# Release builds of grabarr (with the frontend embedded). grabarr is built twice: linked against glibc for the default
# image and grabarr-<arch>-linux-gnu.tar.gz (it needs glibc 2.31 or later: Debian 11, Ubuntu 20.04), and static (musl)
# for the -musl image and grabarr-<arch>-linux-musl.tar.gz. The musl build has mimalloc in place of musl's allocator,
# which is slow and keeps the memory the server frees. The release files, in out/, are only these archives, flat
# (`tar xz grabarr` extracts the binary): the binary, the example config, the README and the licenses. The images'
# binaries are in image/.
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
  stage=target/package/${name}
  mkdir -p "${stage}"
  install -m 0755 "${binary}" "${stage}/grabarr"
  install -m 0644 config.example.toml README.md LICENSE-MIT LICENSE-APACHE "${stage}/"
  # The same files give the same archive: no owner, times or order of the machine it was made on.
  tar -C "${stage}" --owner=0 --group=0 --numeric-owner --sort=name --mtime=@0 -c grabarr config.example.toml \
    README.md LICENSE-MIT LICENSE-APACHE | gzip -n > "out/${name}.tar.gz"
  # The images' binaries: not release files.
  cp "${binary}" "image/grabarr-${arch}-${libc}"
done
ls -l out image
