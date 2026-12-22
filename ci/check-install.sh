#!/bin/bash
# Checks of a finished install (ci/Dockerfile): the tools resolve, and a login
# shell starts. The tools are listed from what mise installed, so a new one is
# covered without an edit here.
set -euo pipefail

shims="$HOME/.local/share/mise/shims"
export PATH="$shims:$HOME/.local/bin:$PATH"
failed=0

fail() {
  printf "FAILED  %s\n" "$1" >&2
  failed=1
}

for shim in "$shims"/*; do
  target="$(mise which "${shim##*/}" 2>/dev/null || true)"
  if [ ! -x "$target" ]; then
    fail "${shim##*/} is a shim that leads to no program"
  elif ldd "$target" 2>/dev/null | grep "not found"; then
    fail "${shim##*/} lacks a shared library"
  fi
done

for file in .zshrc .gitconfig .config/dotfiles/secrets.env .claude/settings.json .oh-my-zsh/completions/_mise; do
  [ -s "$HOME/$file" ] || fail "~/$file is missing"
done

output="$(zsh -ic 'command -v mise' 2>&1 < /dev/null)" || fail "zsh does not start: $output"

[ "$failed" -eq 0 ] && printf "%s programs of mise resolve, and zsh starts\n" "$(find "$shims" -mindepth 1 | wc -l)"
exit "$failed"
