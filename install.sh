#!/bin/sh
# box installer: turns a fresh Ubuntu 24.04+/Debian 12+ machine into a
# remote AI-coding box. Safe to re-run; it converges instead of reinstalling.
#
#   curl -fsSL https://box.ommishra.in/install.sh | sh
#
# It downloads the latest box release, checks it against the release's
# SHA256SUMS, unpacks it to /opt/box and runs `box apply`. It asks for sudo
# when it isn't run as root. POSIX sh, so `| sh` and `| bash` both work.
#
# Options go after `sh -s --`, e.g.  … | sh -s -- --github-keys you --hostname box
#   --user NAME               account to set up (default: you, or "dev" when run as root)
#   --hostname NAME           hostname and Tailscale machine name
#   --github-keys USER        import SSH keys from github.com/USER.keys
#   --tailscale-authkey KEY   join your tailnet unattended (used once, never saved)
#   --modules "A B"           opt-in modules, e.g. "postgres redis"
#   --version X.Y.Z           install this release instead of the latest
#   --ref REF                 install a git branch or tag instead of a release (box development)
#   --no-apply                install box and write /etc/box/box.conf, but don't run `box apply`
#
# Any BOX_* setting from box.conf also works as an environment variable, as do
# BOX_TAILSCALE_AUTHKEY, BOX_REF, BOX_REPO and BOX_RELEASES_URL (for forks).
set -eu

BOX_CONFIG_KEYS="BOX_USER BOX_HOSTNAME BOX_TIMEZONE BOX_LANGS BOX_AGENTS BOX_MODULES BOX_DOCKER
  BOX_FIREWALL BOX_PUBLIC_PORTS BOX_SUDO_NOPASSWD BOX_SSH_PASSWORD_AUTH BOX_SSH_GITHUB_USER"

say() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fail() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
box installer

  curl -fsSL https://box.ommishra.in/install.sh | sh
  curl -fsSL https://box.ommishra.in/install.sh | sh -s -- [options]

Options:
  --user NAME               account to set up (default: you, or "dev" when run as root)
  --hostname NAME           hostname and Tailscale machine name
  --github-keys USER        import SSH keys from github.com/USER.keys
  --tailscale-authkey KEY   join your tailnet unattended (used once, never saved)
  --modules "A B"           opt-in modules, e.g. "postgres redis"
  --version X.Y.Z           install this release instead of the latest
  --ref REF                 install a git branch or tag instead of a release
  --no-apply                install box but don't run `box apply` yet
EOF
}

# as_root CMD... — run CMD as root, through sudo when we aren't root.
as_root() {
  if [ -n "$sudo" ]; then sudo "$@"; else "$@"; fi
}

apt_root() { as_root env DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get "$@"; }

main() {
  version=${BOX_INSTALL_VERSION:-} ref=${BOX_REF:-} apply=yes tmp=""
  while [ $# -gt 0 ]; do
    case $1 in
      --user | --hostname | --github-keys | --tailscale-authkey | --modules | --version | --ref)
        [ $# -ge 2 ] || fail "$1 needs a value (see --help)"
        case $1 in
          --user) BOX_USER=$2 ;;
          --hostname) BOX_HOSTNAME=$2 ;;
          --github-keys) BOX_SSH_GITHUB_USER=$2 ;;
          --tailscale-authkey) BOX_TAILSCALE_AUTHKEY=$2 ;;
          --modules) BOX_MODULES=$2 ;;
          --version) version=${2#v} ;;
          --ref) ref=$2 ;;
        esac
        shift 2
        ;;
      --no-apply) apply=no; shift ;;
      -h | --help) usage; exit 0 ;;
      *) fail "unknown option '$1' (see --help)" ;;
    esac
  done

  # Root, or sudo. The account defaults to whoever ran this: that's who'll SSH in.
  invoker=""
  if [ "$(id -u)" -eq 0 ]; then
    sudo=""
    [ "${SUDO_USER:-root}" = root ] || invoker=$SUDO_USER
  else
    command -v sudo >/dev/null 2>&1 || fail "run this as root, or install sudo first"
    sudo=sudo
    invoker=$(id -un)
    say "box installs system-wide, so it uses sudo (it may ask for your password)"
    sudo -v || fail "sudo didn't work for $invoker, so run this as root instead"
  fi

  [ -r /etc/os-release ] || fail "can't identify this OS (/etc/os-release missing)"
  os=$(. /etc/os-release && printf '%s' "${ID:-unknown}")
  case $os in
    ubuntu | debian) ;;
    *) fail "unsupported OS '$os': box runs on Ubuntu 24.04+ and Debian 12+" ;;
  esac

  say "preparing"
  # A fresh server is often still running unattended-upgrades: wait for it
  # instead of failing on the dpkg lock, and retry flaky downloads.
  # (core/10-system.sh keeps this file.)
  printf '%s\n' '// Managed by box (core/10-system.sh).' 'DPkg::Lock::Timeout "600";' 'Acquire::Retries "5";' |
    as_root tee /etc/apt/apt.conf.d/50box >/dev/null
  apt_root update -qq
  pkgs="ca-certificates curl tar gzip"
  [ -z "$ref" ] || pkgs="$pkgs git"
  # shellcheck disable=SC2086 # a word list
  apt_root install -y -qq --no-install-recommends $pkgs >/dev/null

  root=/opt/box
  if [ -n "${BOX_LOCAL_SRC:-}" ]; then
    say "installing box from $BOX_LOCAL_SRC"
    as_root rm -rf "$root"
    as_root cp -a "$BOX_LOCAL_SRC" "$root"
  elif [ -n "$ref" ]; then
    repo=${BOX_REPO:-https://github.com/boxlx/box.git}
    if as_root test -d "$root/.git"; then
      say "updating box in $root ($ref)"
      as_root git -C "$root" fetch -q origin "$ref"
      as_root git -C "$root" reset -q --hard FETCH_HEAD
    else
      say "downloading box ($ref)"
      as_root rm -rf "$root"
      as_root git clone -q --depth 1 --branch "$ref" "$repo" "$root"
    fi
  else
    install_release
  fi
  as_root ln -sf "$root/bin/box" /usr/local/bin/box

  as_root install -d -m 755 /etc/box /etc/box/modules
  if ! as_root test -f /etc/box/box.conf; then
    as_root install -m 644 "$root/share/box.conf" /etc/box/box.conf
    if [ -z "${BOX_USER:-}" ] && [ -n "$invoker" ]; then
      BOX_USER=$invoker
    fi
  fi
  # Save any BOX_* options given on the command line (never secrets).
  isset="" val=""
  for key in $BOX_CONFIG_KEYS; do
    eval "isset=\${$key+x}"
    if [ -n "$isset" ]; then
      eval "val=\$$key"
      as_root /usr/local/bin/box config set "$key" "$val" >/dev/null
    fi
  done

  if [ "$apply" = no ]; then
    say "$(/usr/local/bin/box version) is installed. Check /etc/box/box.conf, then run: sudo box apply"
    exit 0
  fi
  [ -z "$tmp" ] || rm -rf "$tmp" # exec skips the EXIT trap
  # Secrets go through the environment, never the command line (where `ps` shows them).
  export BOX_TAILSCALE_AUTHKEY="${BOX_TAILSCALE_AUTHKEY:-}" GITHUB_TOKEN="${GITHUB_TOKEN:-}" MISE_GITHUB_TOKEN="${MISE_GITHUB_TOKEN:-}"
  if [ -n "$sudo" ]; then
    exec sudo --preserve-env=BOX_TAILSCALE_AUTHKEY,GITHUB_TOKEN,MISE_GITHUB_TOKEN /usr/local/bin/box apply
  fi
  exec /usr/local/bin/box apply
}

# install_release — download a release, check it against its SHA256SUMS and
# put it in $root. Downloads run as the calling user; only unpacking is root.
install_release() {
  releases=${BOX_RELEASES_URL:-https://github.com/boxlx/box/releases}
  if [ -n "$version" ]; then
    url=$releases/download/v$version
    say "downloading box v$version"
  else
    url=$releases/latest/download
    say "downloading the latest box release"
  fi
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  curl -fsSL --retry 3 -o "$tmp/box.tar.gz" "$url/box.tar.gz" ||
    fail "couldn't download $url/box.tar.gz${version:+ (is v$version a box release?)}"
  curl -fsSL --retry 3 -o "$tmp/SHA256SUMS" "$url/SHA256SUMS" ||
    fail "couldn't download $url/SHA256SUMS"
  (cd "$tmp" && grep -E '^[0-9a-f]{64}[ *]+box\.tar\.gz$' SHA256SUMS | sha256sum -c --status) ||
    fail "box.tar.gz doesn't match the release's SHA256SUMS, so nothing was installed. Try again; if it keeps happening, please report it."
  as_root rm -rf "$root.new"
  as_root mkdir -p "$root.new"
  as_root tar -xzf "$tmp/box.tar.gz" -C "$root.new" --strip-components=1 --no-same-owner
  as_root test -x "$root.new/bin/box" || fail "the release has no bin/box (broken release?)"
  # Swap it in; the old copy (a release or a git checkout) goes away.
  # shellcheck disable=SC2016 # expanded by the inner sh
  as_root sh -c 'rm -rf "$1.old"; if [ -e "$1" ]; then mv "$1" "$1.old"; fi; mv "$1.new" "$1"; rm -rf "$1.old"' sh "$root"
  say "box $(cat "$root/VERSION") checked against SHA256SUMS and installed in $root"
}

# Everything runs from main, so a partial download can't half-execute.
main "$@"
