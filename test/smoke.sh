#!/usr/bin/env bash
# Smoke-test the installer end to end inside a systemd container.
#
#   test/smoke.sh [image]        e.g. ubuntu:26.04 (default), ubuntu:24.04, debian:13
#   KEEP=1 test/smoke.sh ...     leave the container running afterwards
#
# Needs Docker with --privileged. Set GITHUB_TOKEN to avoid GitHub API rate
# limits when mise downloads tools.
set -euo pipefail

base=${1:-ubuntu:26.04}
here=$(cd "$(dirname "$0")/.." && pwd)
slug=${base//[:\/.]/-}
tag="box-test:$slug" name="box-smoke-$slug"

pass() { printf '\033[32mPASS\033[0m %s\n' "$*"; }
fail() { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }
in_box() { docker exec "$name" "$@"; }
as_dev() { docker exec "$name" runuser -u dev -- bash -lc "$1"; }

# Install the way users do: from a release (built from this tree) through the
# release's own install.sh, with BOX_RELEASES_URL pointing at a local copy.
dist=$(mktemp -d)
"$here/scripts/release.sh" "$dist/latest/download" >/dev/null

cleanup() {
  [[ -n ${KEEP:-} ]] || docker rm -f "$name" >/dev/null 2>&1 || true
  rm -rf "$dist"
}
trap cleanup EXIT

echo "--- building test image for $base"
docker build -q -t "$tag" --build-arg BASE="$base" "$here/test" >/dev/null
docker rm -f "$name" >/dev/null 2>&1 || true
docker run -d --name "$name" --hostname box-smoke --privileged --cgroupns=host \
  -v /sys/fs/cgroup:/sys/fs/cgroup:rw --tmpfs /run --tmpfs /run/lock \
  -v "$dist:/releases:ro" "$tag" >/dev/null
in_box systemctl is-system-running --wait >/dev/null 2>&1 || true

# Root gets an SSH key, like a fresh VPS; the installer should hand it to dev.
in_box bash -c 'mkdir -p /root/.ssh && ssh-keygen -q -t ed25519 -N "" -f /root/.ssh/id_ed25519 && cp /root/.ssh/id_ed25519.pub /root/.ssh/authorized_keys'

echo "--- installing"
# A release whose checksum doesn't match must not be installed.
in_box sh -c 'mkdir -p /bad/latest/download && cp /releases/latest/download/* /bad/latest/download/ &&
  sed -i "s/^[0-9a-f]\{8\}/00000000/" /bad/latest/download/SHA256SUMS'
if docker exec -e BOX_RELEASES_URL=file:///bad "$name" sh /bad/latest/download/install.sh --no-apply >/dev/null 2>&1; then
  fail "install.sh accepted a release with a bad checksum"
fi
in_box test ! -e /opt/box || fail "a bad release left /opt/box behind"
pass "a release with a bad checksum is refused"

start=$(date +%s)
docker exec -e BOX_RELEASES_URL=file:///releases -e GITHUB_TOKEN="${GITHUB_TOKEN:-}" "$name" \
  sh /releases/latest/download/install.sh --user dev --hostname box-smoke || fail "install.sh"
pass "install ($(($(date +%s) - start))s)"
[[ "$(in_box box version)" == "box $(<"$here/VERSION")" ]] || fail "box version should match VERSION"
pass "box version: $(in_box box version)"

as_dev 'node --version && bun --version && python --version && gh --version >/dev/null && mise --version >/dev/null' >/dev/null || fail "languages/tools on PATH"
pass "languages and tools on dev's PATH"
as_dev 'claude --version && codex --version && opencode --version' >/dev/null || fail "agents"
pass "agents: claude, codex, opencode"
as_dev 'docker --version' >/dev/null || fail "docker"
pass "docker"
in_box test -L /home/dev/.claude/CLAUDE.md || fail "agent guide linked"
pass "agent guide linked into ~/.claude"

in_box grep -q '^PasswordAuthentication no' /etc/ssh/sshd_config.d/10-box.conf || fail "ssh password auth should be off once a key exists"
in_box ssh -o StrictHostKeyChecking=accept-new -o BatchMode=yes dev@localhost 'command -v claude codex node' >/dev/null ||
  fail "non-interactive ssh sees agents on PATH"
pass "ssh with root's key as dev; non-interactive PATH has agents"

in_box box add postgres redis >/dev/null || fail "box add"
as_dev 'psql -tAc "select 1"' | grep -qx 1 || fail "postgres as dev"
in_box grep -q '^BOX_MODULES="postgres redis"' /etc/box/box.conf || fail "modules recorded in box.conf"
pass "box add postgres redis"
in_box box remove redis >/dev/null || fail "box remove"
in_box grep -q '^BOX_MODULES="postgres"' /etc/box/box.conf || fail "box remove updates box.conf"
pass "box remove redis"

start=$(date +%s)
in_box box apply >/dev/null || fail "re-apply"
pass "re-apply is idempotent ($(($(date +%s) - start))s)"
# box commits /etc around every change (skipped when /etc is unchanged).
commits=$(in_box bash -c "git -C /etc log --format=%s | grep -c '^box: '" || true)
((commits > 0)) || fail "etckeeper restore points"
[[ -z "$(in_box git -C /etc status --porcelain)" ]] || fail "/etc has uncommitted changes after apply"
pass "restore points in /etc history"

echo
in_box box status || true
echo
pass "all checks on $base"
