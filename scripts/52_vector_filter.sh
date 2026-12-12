#!/usr/bin/env bash
# Vector workload, part 3: the WHERE clause. Real RAG queries are never "nearest 10 of everything";
# they are "nearest 10 of this tenant, this language, this product line". An HNSW index hands over
# candidates in distance order and PostgreSQL applies the filter afterwards. Without iterative scans a
# selective filter leaves you with fewer than k rows, silently. pgvector 0.8 added iterative scans as an
# option, pgvector 1.0 (December 2026) switched them on by default (strict_order). This script shows the
# old default, the new default, the alternatives, and the limit that still applies (hnsw.max_scan_tuples).
source "$(dirname "$0")/00_lib.sh"
[[ "$(q "select to_regclass('item_truth') is not null")" == "t" ]] || die "run 50_vector_seed.sh first"
runf 51_vector_bench.sql
CAT="${CAT:-7}"
sel=$(q "select round(100.0 * count(*) filter (where category = $CAT) / count(*), 2) from items")
ver=$(q "select extversion from pg_extension where extname = 'vector'")
# the library is loaded on first use, so touch a vector before asking for its settings
default_mode=$(psql -X -Atq -c "select '[1]'::vector" -c "select boot_val from pg_settings where name = 'hnsw.iterative_scan'" | tail -1)

say "Filter: category = $CAT (${sel}% of the rows), top-10, ef_search = 40, pgvector $ver (default iterative_scan: $default_mode)"
printf '\n  %-44s %9s %9s %9s %8s %9s\n' variant mean_ms p50_ms p99_ms recall rows/query
printf '  %-44s %9s %9s %9s %8s %9s\n' -------------------------------------------- --------- --------- --------- -------- ---------
bench() { # label, exact, extra settings...
  local label="$1" exact="$2"; shift 2
  local args=(-c "set hnsw.ef_search = 40")
  for s in "$@"; do args+=(-c "$s"); done
  IFS='|' read -r _ mean p50 p99 recall rows < <(psql -X -Atq "${args[@]}" -c "select * from vec_bench(10, $CAT, $exact)")
  printf '  %-44s %9s %9s %9s %8s %9s\n' "$label" "$mean" "$p50" "$p99" "$recall" "$rows"
}
bench "HNSW, iterative_scan = off (default < 1.0)" false "set hnsw.iterative_scan = off"
bench "HNSW, iterative_scan = strict_order"         false "set hnsw.iterative_scan = strict_order"
bench "HNSW, iterative_scan = relaxed_order"        false "set hnsw.iterative_scan = relaxed_order"
bench "HNSW, strict_order, max_scan_tuples = 1000"  false "set hnsw.iterative_scan = strict_order" "set hnsw.max_scan_tuples = 1000"
run "create index if not exists items_category on items (category)" 2>/dev/null
run "analyze items"
bench "B-tree on category, exact distance"          true
run "drop index if exists items_category"

say "What the numbers say"
cat <<EOF
  Without iterative scans, ef_search = 40 means the index hands over about 40 candidates. With ${sel}% of the rows
  matching the filter, about 40 x ${sel}% = $(awk -v s="$sel" 'BEGIN { printf "%.1f", 40 * s / 100 }') of them survive the WHERE clause. You asked for 10.
  Nobody gets an error. The application gets fewer documents, the LLM gets less context, the answer gets worse,
  and no latency dashboard shows it. That was the default up to pgvector 0.8.x.

  Iterative scans keep walking the graph until k rows pass the filter, at a multiple of the latency, and only
  up to hnsw.max_scan_tuples (20,000 by default). The fourth row lowers that budget to show what happens when a
  filter is too selective for it: fewer rows again, again without an error. The default moved the cliff; it did
  not remove it. Count the rows you get back, on your version, with your filters.

  The B-tree row is the cheapest exact answer for a selective filter. Partial HNSW indexes per filter value or
  list partitioning by tenant are the options when the filter values are few and stable (see the pgvector README).
EOF
