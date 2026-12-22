#!/bin/bash
# Shared apt helpers - sourced (not executed) by the Debian setup scripts.
#
# They call apt-get, whose interface is meant for scripts (apt's is not), with
# DEBIAN_FRONTEND=noninteractive: a package asking a debconf question takes the
# default answer instead of stopping an unattended run.

# shellcheck source=run.sh
. "$(dirname "${BASH_SOURCE[0]}")/run.sh"
# shellcheck source=remote.sh
. "$(dirname "${BASH_SOURCE[0]}")/remote.sh"

# Fallbacks so this file is safe to source under `set -u` before the caller has
# defined its own palette.
red="${red:-\e[0;31m}"
no_color="${no_color:-\033[0m}"

# The package lists are refreshed once per run. The flag is exported, so the
# profiles (child processes of the setup script) know it was done already.
export DOTFILES_APT_UPDATED="${DOTFILES_APT_UPDATED:-}"

# The hosts of the third-party apt repositories the profiles add (mise, Docker,
# Teleport, Claude Code). Add the host of a new repository here.
APT_THIRD_PARTY_HOSTS="mise.jdx.dev download.docker.com apt.releases.teleport.dev downloads.claude.ai"

# apt_sudo <apt-get args...>: apt-get as root, non-interactive, with the proxy
# of the caller. sudo resets the environment, and apt only reads the lowercase
# http_proxy, https_proxy, ftp_proxy and no_proxy (an uppercase-only setting is
# passed on in lowercase), so without this the repositories added by the
# profiles (Docker, Teleport, mise, ...) are unreachable behind a corporate proxy.
#
# apt's own proxy setting beats the environment: a machine with an enterprise
# apt mirror usually sets Acquire::http(s)::Proxy to a proxy that only serves the
# mirror, and answers 407 Proxy Authentication Required for any other host. When
# the caller has an outbound proxy, the third-party hosts above are therefore
# pinned to it (a per-host Acquire::https::Proxy::<host> wins over the general
# one), and the mirror keeps going through the proxy apt is configured with.
#
# Nothing may wait on an answer either: debconf takes its defaults, a modified
# configuration file is kept (dpkg would ask on stdin otherwise) and needrestart
# (when installed) only lists the services to restart instead of showing a menu.
# It must not restart them: on a remote machine that can take down the very
# session the setup runs in (sshd, logind, a remote editor's server).
apt_sudo() {
  local name upper value host outbound env_args=() apt_args=()
  for name in http_proxy https_proxy ftp_proxy no_proxy; do
    upper="$(printf "%s" "$name" | tr '[:lower:]' '[:upper:]')"
    value="${!name:-${!upper:-}}"
    if [ -n "$value" ]; then
      env_args+=("$name=$value")
    fi
  done
  outbound="${https_proxy:-${HTTPS_PROXY:-${http_proxy:-${HTTP_PROXY:-}}}}"
  if [ -n "$outbound" ]; then
    for host in $APT_THIRD_PARTY_HOSTS; do
      apt_args+=(-o "Acquire::https::Proxy::$host=$outbound")
    done
  fi
  sudo env ${env_args[@]+"${env_args[@]}"} DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l \
    apt-get ${apt_args[@]+"${apt_args[@]}"} -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"
}

# apt_update: refresh the package lists, unless this run already did.
apt_update() {
  [ "$DOTFILES_APT_UPDATED" = "1" ] && return 0
  run apt_sudo update || return 1
  DOTFILES_APT_UPDATED=1
}

# apt_sources_changed: call it after adding an apt repository, whose packages
# are only known after the next refresh.
apt_sources_changed() {
  DOTFILES_APT_UPDATED=""
}

# Exit status of apt_add_repository when the repository cannot be used (blocked by
# a proxy, down, or answering with something that is not a key), as opposed to a
# repository that serves another key than the published one.
APT_REPOSITORY_UNAVAILABLE=3

# apt_trusted_key <url> <fingerprint> <directory>: download a signing key to
# <directory>/key.asc. It must be one key, with the fingerprint its vendor
# publishes: apt trusts whatever the key signs, so another key is never accepted.
apt_trusted_key() {
  local url="$1" expected="$2" dir="$3" found
  if ! download "$url" "$dir/key.asc"; then
    printf "Warning: could not download %s\n" "$url" >&2
    return "$APT_REPOSITORY_UNAVAILABLE"
  fi
  # A throwaway GNUPGHOME: reading the key must not create or touch ~/.gnupg
  found="$(GNUPGHOME="$dir" gpg --batch --show-keys --with-colons "$dir/key.asc" 2>/dev/null \
    | awk -F: '$1 == "pub" { primary = 1; next } $1 == "fpr" && primary { print $10; primary = 0 }')" || true
  if [ -z "$found" ]; then
    # Typically the block page of a proxy, served with a 200
    printf "Warning: %s does not serve a GPG key\n" "$url" >&2
    return "$APT_REPOSITORY_UNAVAILABLE"
  fi
  if [ "$found" != "$expected" ]; then
    printf "Error: %s is not the expected signing key (expected the fingerprint %s, got: %s)\n" "$url" "$expected" "$found" >&2
    return 1
  fi
}

# apt_add_repository <name> <key url> <key fingerprint> <url> <suite> <component>:
# add a third-party repository, whose packages must be signed by that key. Add its
# host to APT_THIRD_PARTY_HOSTS above too.
#
# Each step is checked: set -e does not apply to a function called from an `if`.
apt_add_repository() {
  local name="$1" key_url="$2" fingerprint="$3" source="$4 $5 $6" tmp status=0
  local keyring="/etc/apt/keyrings/$name.asc"
  # gpg is one of the commons, but a profile can run on its own
  command -v gpg >/dev/null 2>&1 || apt_install gnupg || return 1
  tmp="$(mktemp -d)" || return 1
  apt_trusted_key "$key_url" "$fingerprint" "$tmp" || status=$?
  if [ "$status" -eq 0 ]; then
    sudo install -d -m 755 /etc/apt/keyrings \
      && sudo install -m 644 "$tmp/key.asc" "$keyring" \
      && echo "deb [arch=$(dpkg --print-architecture) signed-by=$keyring] $source" \
        | sudo tee "/etc/apt/sources.list.d/$name.list" > /dev/null || status=1
    apt_sources_changed
  fi
  rm -rf "$tmp"
  return "$status"
}

# apt_remove_repository <name>: undo apt_add_repository. A repository that cannot
# be reached would make every later `apt-get update` fail.
apt_remove_repository() {
  sudo rm -f "/etc/apt/sources.list.d/$1.list" "/etc/apt/keyrings/$1.asc"
  apt_sources_changed
}

# apt_install <package...>: install packages, retrying a few times.
#
# Debian mirrors occasionally fail a fetch mid-run (transient DNS, a mirror
# rotating out behind a round-robin, or a proxy hiccup in CI). A retry picks a
# fresh connection, and refreshes the lists in case they were the problem.
apt_install() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if apt_update && run apt_sudo install -y "$@"; then
      return 0
    fi
    apt_sources_changed
    printf "\n${red}[apt] =>${no_color} apt-get install failed (attempt %s/5), retrying in 10s...\n\n" "$attempt"
    sleep 10
  done
  return 1
}
