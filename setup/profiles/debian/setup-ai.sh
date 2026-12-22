#!/bin/bash
# Profile: AI coding assistants and their tooling (Claude Code, Copilot CLI, Ollama, rtk, direnv)
# Order: 70
set -euo pipefail

# Colorize terminal
red='\e[0;31m'
no_color='\033[0m'

# Get current script path (this file lives in setup/profiles/debian/)
SCRIPT_PATH="$( cd -- "$(dirname "$0")/../.." >/dev/null 2>&1 ; pwd -P )"

# shellcheck source=../../helpers/mise.sh
. "$SCRIPT_PATH/helpers/mise.sh"
# shellcheck source=../../helpers/remote.sh
. "$SCRIPT_PATH/helpers/remote.sh"
# shellcheck source=../../helpers/apt.sh
. "$SCRIPT_PATH/helpers/apt.sh"


# The fingerprint of the key that signs Claude Code's apt repository, as published
# in https://code.claude.com/docs/en/setup (Install with Linux package managers)
CLAUDE_CODE_SIGNER_FINGERPRINT="31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE"

# install_claude_code: from Anthropic's apt repository, `apt upgrade` then keeps it
# current. The stable channel is what the Homebrew cask follows too.
install_claude_code() {
  apt_add_repository claude-code https://downloads.claude.ai/keys/claude-code.asc "$CLAUDE_CODE_SIGNER_FINGERPRINT" \
    https://downloads.claude.ai/claude-code/apt/stable stable main \
    && apt_install claude-code
}

# Ollama has no apt repository. Its install script, which also sets up the systemd
# unit and the GPU drivers, is the one of a pinned release with the sha256 listed in
# the sha256sum.txt of that release, and installs that same version. It does not
# check the archive it downloads: https is what is trusted there.
# renovate: datasource=github-release-attachments depName=ollama/ollama
OLLAMA_RELEASE="v0.40.25"
OLLAMA_INSTALL_SHA256="17659c2456c9e65a3b11056b76da51774911cb822f47bf44f7f3ecc0c40528a8"

# Each step is checked: set -e does not apply to a function called from an `if`
install_ollama() (
  # Not local: bash 3.2 drops a function's locals before the EXIT trap of its
  # subshell runs, and the subshell keeps these variables to itself anyway.
  tmp="$(mktemp -d)" || exit 1
  trap 'rm -rf "$tmp"' EXIT
  fetch_verified "https://github.com/ollama/ollama/releases/download/$OLLAMA_RELEASE/install.sh" \
    "$OLLAMA_INSTALL_SHA256" "$tmp/install.sh" || exit 1
  # The archive is compressed with zstd, which the script needs and does not install
  apt_install zstd || exit 1
  OLLAMA_VERSION="${OLLAMA_RELEASE#v}" sh "$tmp/install.sh"
)

install_lite_setup() {
  printf "\n\n${red}[ai] =>${no_color} Install mise packages\n\n"
  mise_use \
    direnv@latest
}

install_additional_setup() {
  # Install mise packages
  printf "\n\n${red}[ai] =>${no_color} Install mise packages\n\n"
  mise_use \
    copilot@latest \
    rtk@latest


  # Install claude-code cli
  # Like ollama below, nothing else needs it: a failure only warns.
  if [ ! -x "$(command -v claude)" ]; then
    printf "\n\n${red}[ai] =>${no_color} Install claude-code CLI\n\n"
    if ! run install_claude_code; then
      apt_remove_repository claude-code
      printf "Warning: claude-code could not be installed from downloads.claude.ai, skipping it\n" >&2
    fi
  fi


  # Install ollama
  if [ ! -x "$(command -v ollama)" ]; then
    printf "\n\n${red}[ai] =>${no_color} Install ollama %s\n\n" "$OLLAMA_RELEASE"
    if ! run install_ollama; then
      printf "Warning: ollama could not be installed, skipping it\n" >&2
    fi
  fi
}


# Install mise
ensure_mise

# Install lite setup
install_lite_setup

# Install full setup (the default, -l of the setup script turns it off)
if [ "${FULL_MODE_SETUP:-true}" = "true" ]; then
  install_additional_setup
fi
