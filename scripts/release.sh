#!/usr/bin/env bash
# Build a box release into OUTDIR:
#   box.tar.gz   every tracked file under box/ (minus tests and CI), as in the working tree
#   install.sh   the installer, so `releases/latest/download/install.sh` works
#   SHA256SUMS   checksums of both; install.sh and `box update` check box.tar.gz against it
#
#   scripts/release.sh dist
#
# .github/workflows/release.yml runs this on every v* tag. Tests use it too,
# to install exactly what a release would ship.
set -euo pipefail

out=${1:?usage: scripts/release.sh OUTDIR}
here=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$out"
out=$(cd "$out" && pwd)

cd "$here"
version=$(<VERSION)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] || { echo "VERSION '$version' isn't a version like 1.2.3" >&2; exit 1; }

# Same bytes for the same commit: fixed order, owner and mtime; no gzip timestamp.
mtime=$(git log -1 --format=%ct 2>/dev/null || date +%s)
git ls-files -z -- . ':!:test' ':!:.github' |
  tar --null -T - --sort=name --owner=0 --group=0 --numeric-owner --mtime="@$mtime" \
    --transform 's,^,box/,' -cf - |
  gzip -9n >"$out/box.tar.gz"
cp install.sh "$out/install.sh"
(cd "$out" && sha256sum box.tar.gz install.sh >SHA256SUMS)

echo "box $version → $out"
(cd "$out" && cat SHA256SUMS)
