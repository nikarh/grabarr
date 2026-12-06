# grabarr

A small, mobile-first web UI for one job: search [Prowlarr](https://prowlarr.com), grab what you pick to
qBittorrent, and watch it download.

- **Search** the default indexers and categories, or others for one search. Results load as you scroll (no page
  numbers, nothing to lose by going back), and sort by age or size. Each result links to its page on the indexer.
- **Grab** one or many results at once. They go to the default download client, with the default category.
- **Downloads** shows every torrent of that category live: status, progress, speed, ETA. Torrents can be deleted from
  here, files included.
- **Settings**: the download client (any qBittorrent client configured in Prowlarr), the category, and the default
  indexers and search categories. Stored in SQLite, shared by everyone using the instance.

There's no authentication: run it behind a reverse proxy that does it.

The whole thing is one binary (Rust, with the React frontend embedded) shipped in a `FROM scratch` image of about
10 MB that runs as `nobody`, on a read-only filesystem, without any capabilities.

## Running it with Docker Compose

```yaml
services:
  grabarr:
    # `latest` is the newest release, `X.Y.Z` / `X.Y` a release, `main` the tip of main; `-musl` after any of them is
    # the static musl build (see Images).
    image: ghcr.io/nikarh/grabarr:latest
    restart: unless-stopped
    # Everything below is optional hardening; the image works with all of it.
    read_only: true
    cap_drop: [ALL]
    security_opt: [no-new-privileges:true]
    user: "65534:65534"
    volumes:
      - grabarr-data:/data
      - ./grabarr.toml:/config/config.toml:ro
    secrets:
      - prowlarr_api_key
      - qbittorrent_password
    networks: [media]
    # Or publish a port when there's no proxy on the same network: ports: ["127.0.0.1:8080:8080"]
    deploy:
      resources:
        limits:
          memory: 64M

volumes:
  grabarr-data:

secrets:
  prowlarr_api_key:
    file: ./secrets/prowlarr_api_key
  qbittorrent_password:
    file: ./secrets/qbittorrent_password

networks:
  media:
    external: true
```

`grabarr.toml`, with the secrets read from the files compose mounts under `/run/secrets/`:

```toml
[prowlarr]
url = "http://prowlarr:9696"
api_key_file = "/run/secrets/prowlarr_api_key"

[qbittorrent]
password_file = "/run/secrets/qbittorrent_password"
```

Then open it, choose the download client, the category and the default indexers in Settings, and search.

### Images

The image is `ghcr.io/nikarh/grabarr`: `X.Y.Z`, `X.Y` and `latest` for releases, `main` for the newest build of
`main` (also tagged with its version, e.g. `0.2.0-dev.205-abc1234`: the commits up to it, and the commit). It comes
in two variants, neither with a shell or anything else of a distribution:

| Tags | |
| --- | --- |
| `latest`, `X.Y.Z`, `X.Y`, `main` | grabarr linked against glibc, with glibc's loader and the libraries it needs (from Debian), Debian's record of the `libc6` package they come from, so image scanners see which glibc it is, and the CA certificates |
| `latest-musl`, `X.Y.Z-musl`, `X.Y-musl`, `main-musl` | The static musl binary and the CA certificates, with mimalloc for its memory allocator |

The musl build links [mimalloc](https://github.com/microsoft/mimalloc) in place of musl's allocator, which is slow
and keeps the memory the server frees; grabarr and SQLite both allocate with it. It runs with mimalloc's defaults,
which can be changed with its [environment variables](https://microsoft.github.io/mimalloc/environment.html). The
glibc build uses glibc's allocator.

### Hardening options

| Option | What it does | Needed by grabarr? |
| --- | --- | --- |
| `read_only: true` | The container's filesystem is read-only. | Only `/data` is ever written to (the database, with its `-wal` and `-shm` files). No tmpfs is needed: there are no temporary files. |
| `cap_drop: [ALL]` | Drops every Linux capability. | None are used. It listens on 8080, an unprivileged port. |
| `security_opt: [no-new-privileges:true]` | Nothing in the container can gain privileges (setuid, file capabilities). | There's nothing to gain them with: the image holds only the binary, CA certificates and (in the glibc variant) glibc's loader and libraries and their package record. |
| `user: "uid:gid"` | Which user the process runs as. | Any. The image defaults to `65534:65534` (nobody). `/data` in the image is mode `1777`, and a new named volume copies that, so any uid can create the database there. With a bind mount, make the directory writable by that uid. |
| Memory limit | | It needs a few MB; 64M is plenty. |

The image has no shell or package manager: `docker exec` into it won't work, by design. The healthcheck is
built in (`/grabarr healthcheck`, a plain HTTP request to its own `/healthz`) and declared in the image; to declare it
in compose instead:

```yaml
    healthcheck:
      test: ["CMD", "/grabarr", "healthcheck"]
      interval: 30s
```

### Behind a reverse proxy

The proxy must pass WebSocket upgrades on `/api/ws` (Traefik and Caddy do that by default; nginx needs the usual
`Upgrade`/`Connection` headers). The page may be served under a path prefix, as long as the proxy strips it.

Browsers open WebSockets cross-site with the user's cookies, so a page on another site could otherwise drive grabarr
through a proxy's cookie-based authentication. grabarr accepts a WebSocket only when its `Origin` matches the `Host`
(or `X-Forwarded-Host`) of the request; add other origins to `server.allowed_origins` if needed.

### Reaching qBittorrent

grabarr takes the address and username of the qBittorrent client chosen in Settings from Prowlarr, so it has to be
able to reach qBittorrent under the same name. Prowlarr doesn't reveal passwords, though: give it in
`qbittorrent.password` or `qbittorrent.password_file`. If qBittorrent skips authentication for grabarr's subnet
("Bypass authentication for clients in whitelisted IP subnets"), leave both out: grabarr then never logs in, and
only asks for a password if qBittorrent refuses it.
`qbittorrent.url` and `qbittorrent.username` override what Prowlarr has.

qBittorrent rejects requests whose `Host` header names another port than its own (its *host header validation*), so
reach it on the port it listens on, not through a remapped one.

### Without Docker

Every [release](https://github.com/nikarh/grabarr/releases) has the binary for x86_64 Linux in two builds, and the
`latest` pre-release has the newest build of `main`:

- `grabarr-x86_64-linux-gnu.tar.gz`: linked against glibc, which has to be 2.28 or newer (RHEL/Alma/Rocky 8,
  Debian 10, Ubuntu 18.10 and newer).
- `grabarr-x86_64-linux-musl.tar.gz`: static, no dependencies, with mimalloc in place of musl's allocator (see
  [Images](#images)).

Each archive holds the `grabarr` executable, the example config, this README, the changelog and the licenses, with no
directory around them, so this extracts just the executable into the current directory:

```sh
curl -fL https://github.com/nikarh/grabarr/releases/latest/download/grabarr-x86_64-linux-gnu.tar.gz | tar xz grabarr
```

Next to each archive is its SBOM, `<archive>.spdx.json` (SPDX), which lists the crates the binary is built from.
`SHA256SUMS.asc` signs the checksums of the files, so you can verify a download:

```sh
base=https://github.com/nikarh/grabarr/releases/latest/download
curl -fL -O "$base/grabarr-x86_64-linux-gnu.tar.gz" -O "$base/SHA256SUMS" -O "$base/SHA256SUMS.asc"
curl -fL https://raw.githubusercontent.com/nikarh/grabarr/main/docs/signing-key.asc | gpg --import
gpg --verify SHA256SUMS.asc SHA256SUMS
sha256sum --check --ignore-missing SHA256SUMS
tar xzf grabarr-x86_64-linux-gnu.tar.gz grabarr
```

The signing key is "grabarr releases", `990AAEA980944EA7C73CDCD4FCD6BDF753A0EDA4`.

### Verifying

Every release file and image is built by the Publish workflow, which signs a
[provenance attestation](https://docs.github.com/en/actions/concepts/security/artifact-attestations) of it (which
workflow built it, from which commit) and one of its SBOM. The GitHub CLI checks them:

```sh
# Built from this repository by its workflow:
gh attestation verify grabarr-x86_64-linux-gnu.tar.gz --repo nikarh/grabarr
gh attestation verify oci://ghcr.io/nikarh/grabarr:latest --repo nikarh/grabarr
# The signed SBOM:
gh attestation verify grabarr-x86_64-linux-gnu.tar.gz --repo nikarh/grabarr \
  --predicate-type https://spdx.dev/Document/v2.3 --format json --jq '.[].verificationResult.statement.predicate'
```

The binary itself lists the crates it is built from
([cargo-auditable](https://github.com/rust-secure-code/cargo-auditable)), so scanners read them from the executable or
the image without the SBOM: `cargo audit bin grabarr`, `syft grabarr`, `trivy rootfs .`,
`grype ghcr.io/nikarh/grabarr:latest`. The glibc image also carries Debian's record of the `libc6` package its
libraries come from, so scanners match glibc against Debian's advisories; the `-musl` image has no such record. The
images carry BuildKit's SBOM and provenance attestations too:

```sh
docker buildx imagetools inspect ghcr.io/nikarh/grabarr:latest --format '{{json .SBOM}}'
docker buildx imagetools inspect ghcr.io/nikarh/grabarr:latest --format '{{json .Provenance}}'
```

To list what a release file's SBOM holds:

```sh
jq -r '.packages[] | "\(.name) \(.versionInfo)"' grabarr-x86_64-linux-gnu.tar.gz.spdx.json
```

## Configuration

A TOML file, `/config/config.toml` by default (`--config <path>` or `GRABARR_CONFIG` to change it).
[`config.example.toml`](config.example.toml) lists every setting with its default. Every secret `x` can instead be a
file, `x_file`, whose trimmed contents are the value.

## The API

The UI talks to the server over one WebSocket, `/api/ws`, with a small JSON RPC protocol. Every message type is defined
in [`src/api.rs`](src/api.rs), from which the TypeScript types in `web/src/api/generated/` are generated.

- The client sends a request `{"id": "1", "method": "search", "params": {"query": "debian"}}`, or an array of them.
  The ids are the client's own choice.
- Each request gets its own answer as soon as it's done, `{"type": "result", "id": "1", "result": ...}` or
  `{"type": "error", "id": "1", "error": {"code": "upstream", "message": "..."}}`, so the requests of one array run
  concurrently and answer in any order. The UI batches every call made in the same tick into one frame; grabbing ten
  results is one frame and ten answers.
- `torrents.subscribe` answers `null`, then pushes `{"type": "event", "id": "<its id>", "event": ...}`: a snapshot
  of the category's torrents, then only what changed. `unsubscribe` with that id, or disconnecting, ends it. One
  poller of qBittorrent serves all subscribers and stops when none are left.

| Method | Params | Result |
| --- | --- | --- |
| `settings.get` | | `Settings` |
| `settings.update` | `Settings` | `Settings` |
| `indexers.list` | | `Indexer[]` (torrent indexers) |
| `downloadClients.list` | | `DownloadClient[]` (qBittorrent clients) |
| `downloadCategories.list` | `{downloadClientId}` | `string[]` (qBittorrent categories) |
| `searchCategories.list` | | `SearchCategory[]` (Prowlarr's, with subcategories) |
| `search` | `{query, indexerIds?, categories?, offset?, limit?}` | `{releases, nextOffset}` |
| `grab` | `{guid}` | `null` |
| `torrents.subscribe` | | `null`, then `TorrentsEvent`s |
| `torrents.remove` | `{hashes}` | `null` (only torrents of the category; files are deleted) |
| `unsubscribe` | `{id}` | `null` |

`indexerIds` and `categories` left out mean the defaults from the settings; an empty list means all of them. A parent
category (`2000`, Movies) includes its subcategories (`2040`, Movies/HD).

Sorting happens in the UI: Prowlarr can't sort, so it applies to the results loaded so far. While sorted, scrolling
to the end doesn't load more on its own (new results would be sorted in above the reader); a button does.

Grabs name a release by the `guid` of a recent search, and the server downloads it through the link Prowlarr gave:
clients can't make the server fetch arbitrary URLs.

## Development

[mise](https://mise.jdx.dev) installs the tools (Rust comes from `rust-toolchain.toml` through rustup) and runs the
tasks:

| Task | |
| --- | --- |
| `mise run dev` | The backend with `dev/config.toml`, and the Vite dev server at http://localhost:5173 |
| `mise run dev:remote` | Only the Vite dev server, against the grabarr at `GRABARR_REMOTE` (e.g. `https://grabarr.example.com`) |
| `mise run check` | Everything CI checks: formatting, clippy, oxlint, type check, tests, cargo-deny, generated files |
| `mise run fmt` | Format Rust and TypeScript |
| `mise run bindings` | Regenerate the TypeScript API types after changing `src/api.rs` |
| `mise run db:prepare` | Refresh `.sqlx/` after changing a query or a migration |
| `mise run build` | Release binary with the frontend embedded |
| `mise run package` | The release files (glibc and musl builds, with zig, each with its list of crates embedded by cargo-auditable) in `out/` |
| `mise run docker` | Build the image (glibc; `--build-arg VARIANT=musl` for the other) as `grabarr:dev` (`CONTAINER_ENGINE=podman` for podman) |
| `mise run changelog` | Regenerate `CHANGELOG.md` from the commits |

For `mise run dev`, create `dev/config.toml` (the `dev/` directory is ignored by git) from the example, with
`database.path = "dev/grabarr.db"`, `server.listen = "127.0.0.1:8080"`, and
`server.allowed_origins = ["http://localhost:5173"]`.

CI runs `mise run ci` and `cargo deny` on every push and pull request. Releases, the rolling `latest` pre-release built
from `main`, the container images and the signing are described in [docs/releasing.md](docs/releasing.md).

Commits follow [Conventional Commits](https://www.conventionalcommits.org); the changelog is generated from them by
[git-cliff](https://git-cliff.org).

## License

Licensed under either of [Apache License, Version 2.0](LICENSE-APACHE) or [MIT license](LICENSE-MIT) at your option.
