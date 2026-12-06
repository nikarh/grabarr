#!/usr/bin/env bash
# Release builds of grabarr (with the frontend embedded). grabarr is built twice: linked against glibc for the default
# image and grabarr-<arch>-linux-gnu.tar.gz (it needs glibc 2.28 or later: RHEL/Alma/Rocky 8, Debian 10, Ubuntu 18.10
# and newer), and static (musl) for the -musl image and grabarr-<arch>-linux-musl.tar.gz. The musl build has mimalloc
# in place of musl's allocator, which is slow and keeps the memory the server frees. The release files, in out/, are
# only these archives, flat (`tar xz grabarr` extracts the binary): the binary, the example config, the README, the
# changelog and the licenses, and the SBOM of each, <archive>.spdx.json. The images' binaries are in image/. Each
# binary carries the list of crates it was built from (cargo-auditable's .dep-v0 section), which `cargo audit bin`,
# Syft, Trivy and Grype read; the SBOM is Syft's reading of it.
#
#   scripts/package.sh [x86_64|aarch64]
#
# Needs zig, cargo-zigbuild, cargo-auditable and syft (mise run package installs them), jq and a built frontend
# (web/dist).
set -euo pipefail
arch=${1:-x86_64}
case "${arch}" in
  x86_64 | aarch64) ;;
  *) echo "unknown architecture: ${arch}" >&2 && exit 2 ;;
esac
cd "$(dirname "$0")/.."
[[ -f web/dist/index.html ]] || { echo "web/dist is missing: mise run web:build" >&2; exit 1; }
glibc=2.28
musl=${arch}-unknown-linux-musl
gnu=${arch}-unknown-linux-gnu
rustup target add "${musl}" "${gnu}" >/dev/null
# cargo auditable runs `cargo zigbuild` with itself as rustc's wrapper for this workspace's crates, which embeds the
# dependency list in the binary.
cargo auditable zigbuild --locked --release --target "${musl}"
# The suffix sets the oldest glibc the binary runs with.
cargo auditable zigbuild --locked --release --target "${gnu}.${glibc}"

# The glibc build must run on that glibc: no symbol of a newer version, and no library but glibc's own (a -sys crate
# that found a system library with pkg-config would link it dynamically; it has to be built in instead). The images
# carry exactly these libraries (Dockerfile.ci).
gnu_binary=target/${gnu}/release/grabarr
newest=$(objdump -T "${gnu_binary}" | grep -o 'GLIBC_[0-9.]*' | sed 's/GLIBC_//' | sort -uV | tail -1)
if [[ $(printf '%s\n' "${newest}" "${glibc}" | sort -V | tail -1) != "${glibc}" ]]; then
  echo "${gnu_binary} needs glibc ${newest}, newer than ${glibc}" >&2
  exit 1
fi
other=$(readelf -dW "${gnu_binary}" | sed -n 's/.*(NEEDED).*\[\(.*\)\]$/\1/p' \
  | grep -Ev '^(libc\.so\.6|libm\.so\.6|libpthread\.so\.0|libdl\.so\.2|librt\.so\.1|ld-linux.*)$' || true)
if [[ -n "${other}" ]]; then
  echo "${gnu_binary} links libraries other than glibc's:" ${other} >&2
  exit 1
fi
# Both carry their dependency list (stripping keeps the section).
for binary in "target/${musl}/release/grabarr" "${gnu_binary}"; do
  readelf -S -W "${binary}" | grep -q ' \.dep-v0 ' || { echo "${binary} has no dependency list" >&2; exit 1; }
done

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
  install -m 0644 config.example.toml README.md CHANGELOG.md LICENSE-MIT LICENSE-APACHE "${stage}/"
  # The same files give the same archive: no owner, times or order of the machine it was made on.
  tar -C "${stage}" --owner=0 --group=0 --numeric-owner --sort=name --mtime=@0 -c grabarr config.example.toml \
    README.md CHANGELOG.md LICENSE-MIT LICENSE-APACHE | gzip -n > "out/${name}.tar.gz"
  sbom=out/${name}.tar.gz.spdx.json
  SYFT_CHECK_FOR_APP_UPDATE=false syft scan -q "out/${name}.tar.gz" -o "spdx-json=${sbom}"
  jq -e '[.packages[] | select(.name == "grabarr")] | length == 1' "${sbom}" > /dev/null \
    || { echo "${sbom} doesn't list the grabarr crate" >&2; exit 1; }
  # The images' binaries: not release files.
  cp "${binary}" "image/grabarr-${arch}-${libc}"
done
ls -l out image
