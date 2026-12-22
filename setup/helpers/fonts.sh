#!/bin/bash
# Shared font helper - sourced (not executed) by the base profiles.

# shellcheck source=remote.sh
. "$(dirname "${BASH_SOURCE[0]}")/remote.sh"

NERD_FONTS_VERSION="v3.5.1"
# <archive> <sha256>, from the SHA-256.txt of the release
NERD_FONTS="
Hack fa24da7de7cefe7766614d27762570b20453c852fc1d5b657111666df9a5e449
NerdFontsSymbolsOnly fdca3682534f6f65e1ccb2345b0362ccf67d9b8eca7c8025330946e93e2473bc
"

# Install the nerd fonts neovim needs into ~/.fonts, all of them or none.
# Each step is checked: set -e does not apply to a function called from an `if`.
install_nerd_fonts() (
  # Not local: bash 3.2 drops a function's locals before the EXIT trap of its
  # subshell runs, and the subshell keeps these variables to itself anyway.
  tmp="$(mktemp -d)" || exit 1
  trap 'rm -rf "$tmp"' EXIT
  while read -r font sha256; do
    [ -n "$font" ] || continue
    fetch_verified "https://github.com/ryanoasis/nerd-fonts/releases/download/$NERD_FONTS_VERSION/$font.zip" \
      "$sha256" "$tmp/$font.zip" || exit 1
    # -o: both archives ship a README.md and a LICENSE, and the question unzip
    # asks before it replaces a file has no answer in an unattended run.
    unzip -qo "$tmp/$font.zip" -d "$tmp/fonts" || exit 1
  done <<< "$NERD_FONTS"
  mkdir -p "$HOME/.fonts" && cp -R "$tmp/fonts/." "$HOME/.fonts/"
)
