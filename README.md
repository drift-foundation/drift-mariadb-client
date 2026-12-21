# mariadb-client

Drift user-land MariaDB client library.

Published as signed packages for normal third-party consumption. Not part of Drift stdlib. For integration into your project, see `docs/integration-guide.md`.

## Packages

1. `packages/mariadb-wire-proto`
- Low-level MariaDB wire protocol implementation.
- Packet codec, handshake/auth, command/response state machine.

2. `packages/mariadb-rpc`
- Stored-procedure-oriented client API on top of `mariadb-wire-proto`.
- Drift-friendly call and result mapping for app code.

## Scope (MVP)

- MariaDB server versions controlled by project.
- Basic auth mode(s) only.
- TLS disabled for MVP.
- Stored procedure workflow first (via `COM_QUERY` path).

## Documentation

- **Integration guide** (consuming this library from another project): `docs/integration-guide.md`
- RPC usage guide: `docs/effective-mariadb-rpc.md`
- Wire-proto usage guide: `docs/effective-mariadb-wire-proto.md`

## Protocol References

- MariaDB Client/Server Protocol (overview): https://mariadb.com/docs/server/reference/clientserver-protocol
- Packet format: https://mariadb.com/docs/server/reference/clientserver-protocol/0-packet
- Connection/handshake phase: https://mariadb.com/docs/server/reference/clientserver-protocol/1-connecting/connection
- MariaDB vs MySQL protocol differences: https://mariadb.com/docs/server/reference/clientserver-protocol/mariadb-protocol-differences-with-mysql
- Accessed: 2026-02-17

## Dependencies

- `bash`
- `just`
- `docker` with Compose support (`docker compose` or `docker-compose`)
- `mariadb` CLI client (used for schema loading, manual queries, and capture workflows)
- `drift` toolchain (`driftc` compiler + `drift` CLI for prepare/deploy)

### New machine check

Before bringing up a local MariaDB instance, verify both Docker and Compose are available:

- `docker --version`
- `docker compose version`

If `docker` exists but `docker compose` does not, install the Compose plugin before running `just db-up ...`.

Also verify your user can talk to the Docker daemon without `sudo`:

- `docker ps`

If Docker is installed but you get a permission error for `/var/run/docker.sock`, add your user to the `docker` group and start a new shell session:

- `sudo usermod -aG docker "$USER"`
- `newgrp docker`

### Environment

| Variable | Required | Default | Purpose |
|----------|----------|---------|---------|
| `DRIFTC` | yes | — | Path to `driftc` compiler |
| `DRIFT_PKG_ROOT` | no | `build/deploy` | Package library root for `just prepare` / `just deploy` |
| `DRIFT_SIGN_KEY_FILE` | for deploy | — | Ed25519 signing key file (cert-claim signer under trust-v1) |
| `DRIFT_LANG_ROOT` | for `just author-claim` | `~/src/drift-lang` | drift-lang source root providing `tools.drift_author` |

### Package Lifecycle

This project uses `drift/manifest.json` to define two co-artifacts (`mariadb-wire-proto` and `mariadb-rpc`) with versioning, dependency resolution, and signed artifact publishing.

- `just prepare` — resolve dependencies and write `drift/lock.json`
- `just author-claim` — re-mint `drift/<pkg>.author-claim` for both libraries
  after any source change that affects SCI (modules, assets, deps, version).
  The committed author-claims are what `drift deploy` consumes to emit
  cert-claims; the author key never enters the deploy host.
- `just deploy` — build, sign (cert-claim), smoke-test, and publish both
  packages to `DRIFT_PKG_ROOT`. If no `--cert-suite-*` flag is present in
  ARGS the recipe injects `--cert-suite-id mariadb-client/dev` and
  `--cert-suite-no-evidence`, so the inner-dev loop (`just stress`, `just
  perf`, which call bare `deploy`) works standalone. The orchestrator's
  release certification flow calls `drift deploy` directly with its own
  `--cert-suite-id` and `--cert-suite-evidence-sha256`; it does not flow
  through this recipe.

### Certification Gates

The workspace orchestrator treats three `just` commands as the repo's public certification interface. Each must return clean pass/fail via exit code. A repo is certification-ready only when all three gates pass.

| Gate | What it validates | Compilation path |
|------|-------------------|-----------------|
| `just test` | Correctness and memory safety | Local source roots (fast dev loop) |
| `just stress` | Protocol contamination under concurrency | Deployed signed `.zdmp` packages |
| `just perf` | Wire-level performance regression | Deployed signed `.zdmp` packages |

**`just stress` and `just perf` depend on `just deploy`.** They build, sign, and publish both packages before compiling test/perf scenarios against the deployed `.zdmp` artifacts. This is intentional — it exercises the real signed-package consumption path that downstream consumers use, including `.zdmp` metadata parsing, namespace trust verification, and transitive dependency resolution. A failure during the deploy/package-production phase is a certification failure.

#### `just test` — correctness and safety

Runs the full test suite (unit + live/e2e) under three safety modes sequentially:

1. **Plain** — baseline correctness
2. **ASAN** (`DRIFT_ASAN=1`) — address sanitizer
3. **Memcheck** (`DRIFT_MEMCHECK=1`) — valgrind memory checking

Compiles from local source roots via the manifest. No deploy step required.

Preconditions:
- `DRIFTC` is set
- Local MariaDB instance running at `127.0.0.1:34114` (`just db-up mdb114-a` loads the fixture schema at container init)

#### `just stress` — protocol contamination stress

Runs 5 concurrent stress scenarios (16 workers x 50 iterations each) against a live MariaDB instance through the real `mariadb-rpc` API:

1. Connection churn (rapid connect/call/close)
2. Pool-reuse contamination (partial consume + reset + state verification)
3. Interleaved multi-resultset (mixed consume/skip patterns)
4. Transaction boundary stress (commit/rollback + reset + state verification)
5. Error path cycling (alternating success/ServerErr + connection reuse)

Compiles from deployed `.zdmp` packages via `--package-root` + `--dep`.

Preconditions:
- Same as `just test`
- `DRIFT_SIGN_KEY_FILE` is set (cert-claim signer for `just deploy` under trust-v1)
- `drift/<pkg>.author-claim` files committed and current (`just author-claim` if stale)
- `drift/trust.json` present with v1 role grants for both namespaces

#### `just perf` — performance regression gate

Runs RPC scenarios through a wire-capture proxy, measures bytes/packets on the wire, and compares against a machine-pinned baseline. Fails if any wire metric regresses more than 5% from baseline. Fails closed if no baseline exists for this machine.

Machine identity: baselines are keyed by `/etc/machine-id` for exact host pinning.

- `just perf` — run scenarios and gate against baseline
- `just perf-record-baseline` — snapshot current results as the baseline for this machine

Preconditions:
- Same as `just stress`
- Local proxy port `127.0.0.1:34115` available
- Baseline recorded for this machine (`perf/baselines/<machine-id>.json`)

See `perf/README.md` for result format and scenario details.

### Trust and Deploy Prerequisites

`just stress` and `just perf` compile test code against the deployed signed packages, not local source trees. As of `mariadb-wire-proto` 0.6.2 / `mariadb-rpc` 0.8.2 the source tree is aligned to the 0.34.1 toolchain surface (strict `std.json.parse()` replaces the removed `parse_strict()`; the perf harness reads `driftc --version --json`), on top of the 0.33.91 borrow rules (a parameter declared `&T`/`&mut T` supplies the borrow; source-written argument borrows are rejected), so building this repo requires **driftc 0.34.1+ / ABI 22** (0.34.0 was withdrawn before certification and must not be used). Historical trust-format floor, kept for context: the trust **model** is trust-v1 (role-tagged author/certifier claims + a v1 trust store), but the signed **claim bodies are schema v2 and provenance is schema v4** as of driftc 0.33.57. Older toolchains in `[0.32.x, 0.33.56]` parse only v1 claim bodies and will reject these artifacts. (Both are higher floors than the `>= 0.33.17` shared-test-runner requirement the cert gates check.) This requires:

1. **Cert-claim signing key** — `DRIFT_SIGN_KEY_FILE` must point to an Ed25519 seed. `drift deploy` uses it to sign each artifact's `.cert-claim.<kid>.json`.
2. **Author-claims committed** — `drift/mariadb-wire-proto.author-claim` and `drift/mariadb-rpc.author-claim` must exist (run `just author-claim` after any SCI-affecting source change).
3. **Project trust store** — `drift/trust.json` (v1 role-tagged) grants `authors` and `certifiers` roles for `mariadb.wire.proto.*` and `mariadb.rpc.*` to the kids that signed the sidecars.

The trust store is checked into the repo so that `driftc --package-root build/deploy` accepts the locally-deployed packages without any ambient user trust. Downstream consumers use the same mechanism in their own project trust store, populated via `drift trust import` against the published `.author-claim`.

If any of the three pieces is missing or stale (e.g. the version was bumped but `just author-claim` was not re-run), `just stress` / `just perf` fail at compile time with a verification error. That is intentional — it validates the trust chain end-to-end.

### Build Support Flags

- `DRIFT_ASAN=1` — address sanitizer (sets `ASAN_OPTIONS=detect_leaks=0:halt_on_error=1`). Incompatible with `DRIFT_MEMCHECK`/`DRIFT_MASSIF`.
- `DRIFT_MEMCHECK=1` — runs binaries under `valgrind --tool=memcheck`
- `DRIFT_MASSIF=1` — runs binaries under `valgrind --tool=massif`
- `DRIFT_ALLOC_TRACK=1` — enables allocator tracking instrumentation
- `DRIFT_OPTIMIZED=1` — passes `--optimized` to driftc

### Dev Workflows (not certification gates)

These are lighter-weight, source-level workflows for the inner dev loop. They compile from local source roots (no deploy required) and are not part of the orchestrator's certification interface.

#### Individual test recipes

All dev test recipes use `--manifest drift/manifest.json --artifact <name>` to derive source roots from the manifest. Co-artifact dependencies compile against local source trees.

- `just test-unit` — unit tests only (no DB): `wire-check` + `rpc-check`
- `just test-live` — live/e2e tests (needs DB)
- `just wire-check` / `just wire-check-unit <file>` — wire-proto unit tests
- `just rpc-check` / `just rpc-check-unit <file>` — RPC unit tests
- `just wire-compile-check [file]` — compile-only check

### Wire Capture Proxy (Fixture Generation)

- `just wire-capture <scenario> <listen_port> <target_port> [target_host]`
  - Starts a one-shot TCP MITM proxy and records both directions as raw `.bin` chunks.
  - Output root: `tests/fixtures/scenarios/bin/<scenario>/<run-id>/`
  - Files written per run:
    - `manifest.json`
    - `events.jsonl` (ordered chunk metadata)
    - `0000_c2s.bin`, `0001_s2c.bin`, ...
    - `summary.json`
    - `scenario.sql` (SQL transcript when extracted; see packetized step below)

Example against local DB instance `mdb114-a`:

1. Start capture proxy:
   - `just wire-capture handshake_mdb114a 34115 34114`
2. Point your client to `127.0.0.1:34115` (proxy), not directly to `34114`.
3. Run the handshake/query scenario once; proxy exits when connection closes.
4. Inspect captured binaries under:
   - `tests/fixtures/scenarios/bin/handshake_mdb114a/<run-id>/`

Important:
- For fixture extraction/replay parsing, capture plaintext protocol sessions (disable TLS in the client).
- Example for mariadb CLI:
  - `mariadb --ssl=OFF -h 127.0.0.1 -P 34115 -u root -prootpw -e "SELECT VERSION();"`

### Packetized Replay Fixtures

Use capture runs to build deterministic packet fixtures (no live TCP needed in tests):

1. List captured runs:
   - `just wire-capture-list`
2. Extract one run into packetized artifacts:
   - `just wire-fixture-extract <scenario> <run-id>`
3. Output is written to:
   - `tests/fixtures/packetized/<scenario>/<run-id>/`
4. Key files:
   - `c2s_packets.json`
   - `s2c_packets.json`
   - `c2s_stream.bin`
   - `s2c_stream.bin`
   - `manifest.json`
   - `scenario.sql` (reconstructed SQL transcript from COM_QUERY packets)
5. `wire-fixture-extract` also writes matching `scenario.sql` into:
   - `tests/fixtures/scenarios/bin/<scenario>/<run-id>/scenario.sql`

Notes:
- Packetization reconstructs MariaDB packet boundaries from the TCP stream (`3-byte length + 1-byte sequence + payload`).
- These packetized files are intended for deterministic replay tests without running a live DB instance.

## Local MariaDB Dev Instances

### Layout (generated, not checked in)

- `tmp_db_instances/<instance>/runtime/run.env` (includes `CONFIG_DIGEST`)
- `tmp_db_instances/<instance>/config/compose.yaml`
- `tmp_db_instances/<instance>/config/conf.d/my.cnf`

### Naming and auto-port scheme

- Use instance names like `mdb114-a`, `mdb114-b`, `mdb114-c`.
- Port formula: `34000 + version + (slot_index - 1) * 5`.
- Examples:
- `mdb114-a` -> `34114`
- `mdb114-b` -> `34119`
- `mdb114-c` -> `34124`

### Commands (`just db-*`)

- `just db-create mdb114-a`
- `just db-up mdb114-a`
- `just db-ps mdb114-a`
- `just db-logs mdb114-a`
- `just db-sql mdb114-a "SELECT 1;"`
- `just db-load-schema mdb114-a`
- `just db-down mdb114-a`
- `just db-rm mdb114-a`
- Override host port and image (default image is MariaDB 11.4.10 pinned by digest, see `DEFAULT_IMAGE` in `tools/db_instance.sh`):
- `just db-create mdb114-b 34080 mariadb@sha256:<digest>`

Recommended first-run sequence on a new machine:

1. `just db-create mdb114-a`
2. `docker compose version`
3. `docker ps`
4. `mariadb --version`
5. `just db-up mdb114-a` (waits until healthy; the fixture schema is loaded at container init)

### Notes

- The instances are test fixtures, not durable servers. The datadir (`/var/lib/mysql`, 2 GiB) and server tmpdir (`/tmp`, 512 MiB) are tmpfs, and the server runs with `--innodb-flush-log-at-trx-commit=2 --sync-binlog=0 --innodb-doublewrite=0`, so gate timings measure the client and server, not the host disk's fsync latency. No test depends on data surviving a server or container restart.
- A stopped or restarted container comes back empty; the image re-initializes it and loads `tests/fixtures/appdb_schema.sql` (mounted into `docker-entrypoint-initdb.d`). `just db-load-schema` still reloads the schema into a running instance.
- Config is fingerprinted: `create` records a digest over the rendered `run.env`, `my.cnf` and `compose.yaml`, and the container carries it as label `org.drift-foundation.config-digest` (plus `org.drift-foundation.project=drift-mariadb-client`). `up` refuses an instance whose generated files differ from what the current `tools/db_instance.sh` renders, or a same-named container with a different or missing digest, and prints the remedy (`just db-rm <i> && just db-create <i> && just db-up <i>`). Nothing is recreated automatically. `just db-ps` shows the expected, declared and container digests.
- `up`, `down` and `rm` refuse a container that is not ours (no project label and not created from this instance's `compose.yaml`).
- Config lives under `tmp_db_instances/<instance>/` (`runtime/` and `config/`); no database data is written to the host disk.
- You can run multiple instances concurrently by using distinct instance names.
- `tmp_db_instances/` must stay git-ignored.

### Safety

- Instance names are strictly validated (`^mdb[0-9]+-[a-z]$`).
- `run.env` is never `source`d; expected keys are parsed explicitly.
- Docker compose is invoked with argv arrays (no fragile command-string splitting).

## Repository layout

```text
drift/manifest.json                       # package manifest (artifacts, versions, deps)
drift/lock.json                           # resolved dependency lock (generated by drift prepare)
drift/trust.json                          # v1 role-tagged project trust store (authors + certifiers per namespace)
drift/mariadb-wire-proto.author-claim     # committed v1 author-claim (re-mint via `just author-claim`)
drift/mariadb-rpc.author-claim            # committed v1 author-claim (re-mint via `just author-claim`)
drift/the-drift-foundation.author-profile # publisher identity (human-readable)
packages/
  mariadb-wire-proto/                # wire protocol package
  mariadb-rpc/                       # RPC layer package
build/deploy/                        # deploy output (gitignored)
tests/
  stress/                            # stress test scenarios (certification gate)
perf/
  scenarios/                         # perf benchmark scenarios
  baselines/                         # machine-keyed perf baselines (by /etc/machine-id)
  results/                           # timestamped perf run results
docs/
tools/
```

## Development policy

- Track Drift toolchain `main` (see `AGENTS.md`).
- Regression-first for core defects.
- No workaround-only masking for protocol/concurrency/lifetime bugs.
