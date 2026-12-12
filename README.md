# Thinking clearly about PostgreSQL (and AI) performance

[![lab](https://github.com/dkrautschick/pg_performance/actions/workflows/lab.yml/badge.svg)](https://github.com/dkrautschick/pg_performance/actions/workflows/lab.yml)

Companion repository for the blog post in [`BLOG.md`](BLOG.md) (CMS-ready version in [`BLOG.web.md`](BLOG.web.md), five bullets in [`BLOG_TLDR.md`](BLOG_TLDR.md)), and the foundation for a talk
of the same name. It retells Cary Millsap's *Thinking Clearly about Performance* for PostgreSQL in 2026, server side, client side, and for
vector and AI workloads, and every claim in the post that has a number in it has a script here that produces the number.

The ideas are vendor-neutral; the demos run on PostgreSQL 19 with pgvector 1.0 and three sampling extensions. Every script resets what it
needs, runs a workload with `pgbench` or SQL, and prints the profile, not a single average.

| Script | Millsap idea | What it shows |
|---|---|---|
| `01_setup.sh` | measure what matters | database, extensions, preload check, the settings without which no timing data exists, `pg_test_timing` |
| `10_profile.sh` | the profile is an invoice | the same 15 s as a dashboard (all waits), as an invoice (`pg_stat_statements`), as per-statement wait profiles (`pg_wait_sampling`) and as kernel time (`pg_stat_kcache`) |
| `15_eliminate_calls.sh` | the fastest call is no call | the top line of the invoice, fixed with one index: 16,626 → 14 buffer visits, and what the index costs |
| `20_percentiles.sh` | users feel the variance; the profile must add up | mean vs. p50/p90/p99/max of every transaction; 91% of the client's time is invisible to the server, and a measured breakdown of where it goes (round trips, commit, queueing) |
| `30_queueing.sh` | load, queueing, the knee | 1 … 64 clients on the same query: flat throughput, growing latency, Little's law, retrograde scaling |
| `40_roundtrips.sh` | eliminate calls (client side) | N+1 vs. one query, on localhost and through a latency proxy: 141 ms vs. 2.7 ms for the same 50 rows |
| `50_vector_seed.sh` | capacity | 100,000 clustered embeddings, exact ground truth, HNSW build time, index vs. table vs. `shared_buffers` |
| `51_vector_recall.sh` | requirements have a third axis | `hnsw.ef_search` sweep: latency percentiles *and* recall@10, against exact search |
| `52_vector_filter.sh` | a fast wrong answer | a 1% filter: iterative scans off (pre-1.0 default: 0.3 of 10 rows), strict (1.0 default), relaxed, a tight scan budget, and a plain B-tree |
| `53_vector_footprint.sh` | memory is the capacity | `vector` vs. `halfvec` vs. binary quantization: index size, recall, oversampling |

`run_all.sh` runs everything in the order of the post (about 10 minutes with the defaults), `99_cleanup.sh` undoes it.

## Prerequisites

- `psql` and `pgbench` matching the server (tested with 19; in version 19 `pgbench` and `pg_test_timing` ship with the server package
  `postgresql-19`, not with `postgresql-client-19`). Put them first in your `PATH`, e.g. `export PATH=/usr/lib/postgresql/19/bin:$PATH`.
- `python3` with `numpy` for the vector generator (`tools/gen_vectors.py`); the latency proxy (`tools/latency_proxy.py`) needs only the standard library
- A PostgreSQL server with `pg_stat_statements`, `pg_wait_sampling`, `pg_stat_kcache` and `auto_explain` in `shared_preload_libraries`, and
  pgvector. The Docker stack below has all of it (PostgreSQL 19, pgvector 1.0); for a plain Linux VM without Docker, see
  [Without Docker](#without-docker-a-plain-linux-vm).
  PostgreSQL 18 and pgvector 0.8 work too (the post's November draft was measured there); without `pg_wait_sampling` and `pg_stat_kcache`
  the scripts skip those views and tell you so.

## Quick start

```bash
git clone https://github.com/dkrautschick/pg_performance && cd pg_performance
cp .env.example .env                             # defaults match the Docker stack
docker compose --env-file .env -f docker/compose.yml up -d --build --wait
export PATH=/usr/lib/postgresql/19/bin:$PATH     # version 19 psql and pgbench first

scripts/01_setup.sh              # extensions, checks, pgbench schema (scale 10, 1,000,000 accounts)
scripts/10_profile.sh            # four views of one workload
scripts/15_eliminate_calls.sh    # fix the top line, measure before and after
scripts/20_percentiles.sh        # mean vs. percentiles, the unaccounted-for time and where it goes
scripts/30_queueing.sh           # the knee (STEPS="1 2 4 8 16 32 64", SECS=8)
scripts/40_roundtrips.sh         # N+1 vs. one query (PROXY_DELAY_MS=0.5)
scripts/50_vector_seed.sh        # embeddings, ground truth, HNSW (VEC_ROWS=100000, VEC_DIM=384)
scripts/51_vector_recall.sh      # ef_search vs. latency vs. recall
scripts/52_vector_filter.sh      # filtered vector search (CAT=7)
scripts/53_vector_footprint.sh   # halfvec, binary quantization

scripts/run_all.sh               # all of the above
scripts/99_cleanup.sh            # demo objects and out/; DROP_DB=yes, STOP_STACK=yes for more
```

If you downloaded the files through GitHub's web interface instead of `git clone`, the executable bits are gone: `chmod +x scripts/*.sh tools/*.py`.

The Docker stack pins the server to one CPU core (`PG_CPUSET=0` in `.env`); the clients run on the host and use the others. That keeps
queueing visible and the numbers comparable between a laptop and a 64-core workstation. Set `PG_CPUSET=0-3` to give it four cores.
Raw outputs (pgbench logs, per-transaction latencies) land in `out/`. All knobs are environment variables with defaults in `.env.example`.

### Without Docker: a plain Linux VM

The scripts only need a PostgreSQL server they can reach with `psql`; Docker is just the quickest way to get one with all the extensions.
On Debian or Ubuntu, PostgreSQL 19 and every extension come from the [PostgreSQL apt repository (PGDG)](https://wiki.postgresql.org/wiki/Apt):

```bash
# 1. PGDG repository
sudo apt install -y curl ca-certificates
sudo install -d /usr/share/postgresql-common/pgdg
sudo curl -fsSo /usr/share/postgresql-common/pgdg/apt.postgresql.org.asc https://www.postgresql.org/media/keys/ACCC4CF8.asc
. /etc/os-release
echo "deb [signed-by=/usr/share/postgresql-common/pgdg/apt.postgresql.org.asc] https://apt.postgresql.org/pub/repos/apt $VERSION_CODENAME-pgdg main" |
  sudo tee /etc/apt/sources.list.d/pgdg.list
sudo apt update

# 2. server, extensions, and numpy for the vector generator
sudo apt install -y postgresql-19 postgresql-19-pgvector postgresql-19-pg-wait-sampling postgresql-19-pg-stat-kcache python3-numpy

# 3. the repository's settings (preload libraries, timing, logging), then restart
sed '/^listen_addresses/d' docker/perf.conf | sudo tee /etc/postgresql/19/main/conf.d/perf.conf
sudo systemctl restart postgresql

# 4. password and database as in .env
sudo -u postgres psql -c "alter user postgres password 'perf'" -c "create database perfdb"

# 5. run
cp .env.example .env
export PATH=/usr/lib/postgresql/19/bin:$PATH
scripts/run_all.sh
```

Three things that differ from the Docker stack:

- **Port.** If another PostgreSQL version is already installed, the new cluster gets the next free port (5433, 5434, ...). Check with
  `pg_lsclusters` and set `PG_PORT` in `.env`.
- **Client tools.** In version 19, `pgbench` and `pg_test_timing` are in the server package `postgresql-19`, under
  `/usr/lib/postgresql/19/bin`. Put that directory first in your `PATH`, otherwise an older `pgbench` from another version may run.
- **No CPU pinning.** The Docker stack restricts the server to one core; on a VM the server uses all of them, and the clients compete with
  it for the same CPUs. The demos still work, but queueing appears later and the numbers will not match the post. A 1–2 vCPU VM comes closest.

On RHEL-family systems the packages come from the [PostgreSQL Yum repository](https://yum.postgresql.org/) (`postgresql19-server`,
`pgvector_19`, ...); that route is not tested here.

## The numbers in the post

Measured with the defaults on the Docker stack: PostgreSQL 19.0, pgvector 1.0.0, pg_wait_sampling 1.1.11, pg_stat_kcache 2.3.2,
`shared_buffers = 512MB`, server pinned to one core of a 2-vCPU cloud VM, clients on the other core, December 2026.

| Demo | Result |
|---|---|
| profile | dashboard: 81% CPU, 10% lock waits; invoice: one report = 71% of DB time, 16,568 buffers for 10 rows; kernel: 5.0 s CPU of 15 s runtime |
| eliminate calls | report 69.5 ms → 0.021 ms, 16,626 → 14 buffers per call, index 6.8 MB |
| percentiles | TPC-B mean 2.05 ms, p99 5.91 ms, max 15.2 ms; server-side 0.19 ms of 2.05 ms (91% unaccounted for) |
| where the gap goes | 1 client: 0.11 statements + 0.70 round trips + 0.21 commit + 0.17 rest = 1.18 ms; + 0.87 ms queueing with 4 clients |
| queueing | 1 client 6,895 tps at 0.14 ms; 8 clients 16,076 tps at 0.50 ms; 64 clients 10,220 tps at 6.20 ms (p99 19.9 ms) |
| round trips | 50 rows: N+1 141.5 ms vs. one query 2.7 ms at ~2.7 ms per round trip; server under 0.7 ms in both |
| vector recall | exact 73 ms; HNSW 0.59 ms at recall 0.78 (`ef_search` 10), 0.87 ms at 0.95 (40), 1.40 ms at 0.98 (320) |
| vector filter | 1% filter: iterative scans off 0.3 rows of 10; strict (1.0 default) 6.9 ms, recall 0.81; relaxed 6.6 ms, 0.93; budget 1,000 → 9.4 rows; B-tree + exact 1.09 ms, recall 1.0 |
| footprint | HNSW 195 MB (table 157 MB); `halfvec` 112 MB at recall 0.96; binary 33 MB, recall 0.28 / 0.75 / 0.996 with 40 / 200 / 1,000 candidates |

## Test status, honestly

Every script was run end to end against the Docker stack in this repository (PostgreSQL 19.0, pgvector 1.0.0) with version 19 clients,
once with the defaults (the numbers above) and once from an empty database through `run_all.sh` in reduced mode followed by `99_cleanup.sh`;
`shellcheck` is clean. The same reduced run also passed without Docker, on Ubuntu 24.04 with PostgreSQL 19.0 and pgvector 1.0.0 from
PGDG, installed as in [Without Docker](#without-docker-a-plain-linux-vm). The [`lab` workflow](.github/workflows/lab.yml) repeats the reduced run on every push and every Monday and fails if
the findings the post relies on stop showing up, for example when pgvector changes a default again (1.0 did; see below).

The vector data is synthetic (Gaussian clusters, normalised): good for showing mechanics, unkind to binary quantization, and no substitute for
measuring recall on your own embeddings. HNSW builds are not deterministic, so recall moves by a point or two between runs. The RAG time
breakdown in the post is labelled as an illustration because it is one.

## Layout

```
scripts/   numbered bash scripts, all source scripts/00_lib.sh; run_all.sh, 99_cleanup.sh
sql/       the profile queries (10_*, 11_*, 12_*), the vector schema and benchmark function, pgbench workload files
tools/     gen_vectors.py (clustered embeddings in COPY format), latency_proxy.py (adds a delay per direction)
docker/    Dockerfile (PostgreSQL 19 + pgvector 1.0 + pg_wait_sampling + pg_stat_kcache), compose.yml, perf.conf
docs/      observability.md: every setting in perf.conf, what it buys and what it costs
.github/   lab.yml: builds the stack and runs every demo, weekly and on every push
BLOG.md    the blog post; BLOG.web.md the same text for the CMS (one line per paragraph, no code in headings); BLOG_TLDR.md its five bullets
```

## Notes and gotchas

- **pgvector 1.0 switched `hnsw.iterative_scan` on by default (`strict_order`).** Filtered HNSW queries now return `LIMIT` rows where 0.8.x
  silently returned fewer, at several times the latency, and still only up to `hnsw.max_scan_tuples` (20,000). `52_vector_filter.sh` shows
  both behaviours on any version. Queries that filter on the distance itself can get slower; the pgvector upgrade notes describe the fix.
- **Binary quantization with re-ranking:** with iterative scans off (pgvector < 1.0), a candidate `LIMIT` above `hnsw.ef_search` silently
  stops at `ef_search` rows; on 1.0 defaults the scan continues. `53_vector_footprint.sh` sets `ef_search` to the candidate count either way.
- **`pg_wait_sampling` "CPU" means "not waiting on anything PostgreSQL instruments"**, which includes waiting in the OS run queue. `pg_stat_kcache`
  shows the real CPU seconds; the difference is queueing. `10_profile.sh` shows both side by side.
- **`pg_stat_kcache` does not see reads done by I/O workers.** With `io_method = worker` (the default since PostgreSQL 18) the kernel charges
  reads to the worker processes, so a backend can show 0 bytes of file system reads next to seconds of read time in `pg_stat_statements`.
- **`pg_stat_statements` ends where the statement ends.** Round trips, commit latency seen by the client, pooler waits and the application are
  not in it. `20_percentiles.sh` compares client and server time and measures the difference.
- **`15_eliminate_calls.sh` and `53_vector_footprint.sh` drop the indexes they create** so the other demos start from the same state; `KEEP_INDEX=yes` keeps them.
- **The latency proxy is a demo tool**, not a network emulator: fixed delay, no jitter, and Python adds over a millisecond per round trip on top of the configured delay.

## License

MIT. Measure first, then argue.
