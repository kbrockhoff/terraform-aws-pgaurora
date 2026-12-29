#!/bin/sh
# gen-bulk.sh <count> <pending> [out dir]
# Writes a deterministic bundle of <count> small versioned migrations: CREATE TABLE app.t<n>, an index in
# every tenth file, and one R__ view over the first ten tables. Prints the bundle directory, and the
# path and SHA-256 of bundle.tgz. The first <count> - <pending> files are also written as a separate
# "applied" bundle; apply it first (run.sh does) so <pending> stay pending.
set -eu
count=${1:?count}
pending=${2:?pending}
out=${3:-${TMPDIR:-/tmp}/pgaurora-bulk-$count-$pending}
[ "$pending" -le "$count" ] || { echo "pending must not exceed count" >&2; exit 1; }
rm -rf "$out"
mkdir -p "$out/all" "$out/applied"
n=1
while [ "$n" -le "$count" ]; do
  f=$(printf 'V%04d__create_t%d.sql' "$n" "$n")
  {
    printf 'CREATE TABLE t%d (id bigint PRIMARY KEY, v text);\n' "$n"
    if [ $((n % 10)) -eq 0 ]; then printf 'CREATE INDEX t%d_v_idx ON t%d (v);\n' "$n" "$n"; fi
  } > "$out/all/$f"
  if [ "$n" -le $((count - pending)) ]; then cp "$out/all/$f" "$out/applied/$f"; fi
  n=$((n + 1))
done
first=$((count < 10 ? count : 10))
{
  printf 'CREATE OR REPLACE VIEW bulk_ids AS\n'
  i=1
  while [ "$i" -le "$first" ]; do
    [ "$i" -gt 1 ] && printf 'UNION ALL\n'
    printf 'SELECT %d AS t, id FROM t%d\n' "$i" "$i"
    i=$((i + 1))
  done
  printf ';\n'
} > "$out/all/R__bulk_ids.sql"
for b in all applied; do
  tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -C "$out/$b" -cf - . | gzip -n -9 > "$out/$b.tgz"
done
echo "$out"
echo "$out/all.tgz $( (sha256sum "$out/all.tgz" 2>/dev/null || shasum -a 256 "$out/all.tgz") | cut -d' ' -f1)"
