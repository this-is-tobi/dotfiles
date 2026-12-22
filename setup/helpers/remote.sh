#!/bin/bash
# Shared helpers for downloading files and running remote scripts - sourced (not
# executed) by the setup scripts.

# shellcheck source=run.sh
. "$(dirname "${BASH_SOURCE[0]}")/run.sh"

# The scripts the setup runs from other repositories, pinned to a commit: a run is
# repeatable, and a change over there only gets here through a reviewed update of
# these lines (Renovate proposes it). Set the variable to a branch, a tag or a
# commit to use another one.
#
# Exported: setup-ai-agent.sh, from the tools repository, downloads the files it
# installs at TOOLS_REF as well.
# renovate: datasource=git-refs depName=this-is-tobi/tools branch=main
export TOOLS_REF="${TOOLS_REF:-5d970d97b433008f0a58353a0dac020b5afec283}"
# renovate: datasource=git-refs depName=ohmyzsh/ohmyzsh branch=master
export OMZ_REF="${OMZ_REF:-0893db3e715cd36b26095739aa6ea546d6cf77fc}"
# renovate: datasource=git-refs depName=Homebrew/install branch=main
export HOMEBREW_INSTALL_REF="${HOMEBREW_INSTALL_REF:-6e00322e1cb8d4a9f048a35857771ab8a3f4eb00}"

# Base URL of the author's tools repository
# shellcheck disable=SC2034 # used by the scripts that source this file
TOOLS_RAW_BASE="https://raw.githubusercontent.com/this-is-tobi/tools/$TOOLS_REF"

# download <url> <file>: what every download of the setup goes through. Only https
# is accepted, for the redirects too, and a transient error is tried again.
download() {
  curl -fsSL --proto '=https' --connect-timeout 15 --retry 3 "$1" -o "$2"
}

# run_remote <interpreter> <url> [args...]: download a script, then run it.
#
# Unlike `curl | bash`, the script only runs once the whole download succeeded
# (-f also fails on HTTP errors), so a dropped connection can never execute a
# truncated script.
run_remote() {
  local interpreter="$1" url="$2" tmp status=0
  shift 2
  if dry_run; then
    printf "[dry-run] download %s, then run it: %s <script>" "$url" "$interpreter"
    [ $# -eq 0 ] || printf " %q" "$@"
    printf "\n"
    return 0
  fi
  tmp="$(mktemp)"
  if ! download "$url" "$tmp"; then
    rm -f "$tmp"
    printf "Error: could not download %s\n" "$url" >&2
    return 1
  fi
  "$interpreter" "$tmp" "$@" || status=$?
  rm -f "$tmp"
  return "$status"
}

# sha256_of <file>: print the sha256 of a file (sha256sum on Debian, shasum on macOS).
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d ' ' -f 1
  else
    shasum -a 256 "$1" | cut -d ' ' -f 1
  fi
}

# fetch_verified <url> <sha256> <file>: download url to file (mode 644), only
# when the download has the expected sha256. Otherwise file is left as it was.
#
# For files fetched from a pinned version: a moved tag or a rewritten file is
# refused instead of being installed.
fetch_verified() {
  local url="$1" expected="$2" file="$3" tmp actual
  tmp="$(mktemp "$(dirname "$file")/.$(basename "$file").XXXXXX")"
  if ! download "$url" "$tmp"; then
    rm -f "$tmp"
    printf "Error: could not download %s\n" "$url" >&2
    return 1
  fi
  actual="$(sha256_of "$tmp")"
  if [ "$actual" != "$expected" ]; then
    rm -f "$tmp"
    printf "Error: %s does not have the expected sha256 (expected %s, got %s)\n" "$url" "$expected" "$actual" >&2
    return 1
  fi
  chmod 644 "$tmp"
  mv -f "$tmp" "$file"
}
