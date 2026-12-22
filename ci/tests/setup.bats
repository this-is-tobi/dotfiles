#!/usr/bin/env bats
# The setup helpers, on a throwaway $HOME and without network: `curl`, `sudo`,
# `claude` and `git` are replaced where a helper would reach out or need root.

load helper

# The helpers define a `run` of their own, which hides the one of bats once they
# are sourced: `capture` is the one of bats.
eval "$(declare -f run | sed '1s/^run/capture/')"

setup() {
  use_temp_home "$BATS_TEST_TMPDIR/home"
  unset DOTFILES_DRY_RUN DOTFILES_BACKUP_DIR TOOLS_REF OMZ_REF HOMEBREW_INSTALL_REF
  STUBS="$BATS_TEST_TMPDIR/stubs"
  CALLS="$BATS_TEST_TMPDIR/calls"
  mkdir -p "$STUBS"
  : > "$CALLS"
  export STUBS CALLS
}

# stub <command> [status]: a command that only records how it was called
stub() {
  printf '#!/bin/sh\necho "%s $*" >> "%s"\nexit %s\n' "$1" "$CALLS" "${2:-0}" > "$STUBS/$1"
  chmod 755 "$STUBS/$1"
}

helpers() {
  # shellcheck disable=SC1090
  . "$REPO_ROOT/setup/helpers/$1.sh"
}

# --- setup scripts

@test "an unknown setup flag exits 1, -h exits 0" {
  for os in osx debian; do
    run "$REPO_ROOT/setup/setup-$os.sh" -Z
    [ "$status" -eq 1 ]
    run "$REPO_ROOT/setup/setup-$os.sh" -h
    [ "$status" -eq 0 ]
  done
}

# --- remote.sh

@test "what the setup downloads and runs is pinned to a commit, and can be overridden" {
  for name in TOOLS_REF OMZ_REF HOMEBREW_INSTALL_REF; do
    run bash -c ". '$REPO_ROOT/setup/helpers/remote.sh'; bash -c 'echo \$$name'"
    [[ "$output" =~ ^[0-9a-f]{40}$ ]]
    run env "$name=other" bash -c ". '$REPO_ROOT/setup/helpers/remote.sh'; bash -c 'echo \$$name'"
    [ "$output" = "other" ]
  done
}

@test "a download over plain http, or from a local file, is refused" {
  helpers remote
  echo content > "$BATS_TEST_TMPDIR/source"
  capture download "file://$BATS_TEST_TMPDIR/source" "$BATS_TEST_TMPDIR/copy"
  [ "$status" -ne 0 ]
  [ ! -s "$BATS_TEST_TMPDIR/copy" ]
  capture download "http://127.0.0.1:9/file" "$BATS_TEST_TMPDIR/copy"
  [ "$status" -ne 0 ]
  [[ "$output" == *"rotocol"* ]]
}

@test "a file without the expected sha256 is not installed" {
  helpers remote
  download() { echo "tampered" > "$2"; }
  echo "previous" > "$HOME/file"
  capture fetch_verified https://example.com/file 0000 "$HOME/file"
  [ "$status" -eq 1 ]
  [ "$(cat "$HOME/file")" = "previous" ]
  capture fetch_verified https://example.com/file "$(echo tampered | sha256_of /dev/stdin)" "$HOME/file"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/file")" = "tampered" ]
}

# --- apt.sh

make_signing_key() {
  mkdir -m 700 "$HOME/k"
  gpg --homedir "$HOME/k" --batch --quiet --passphrase '' --quick-gen-key "Repository" default default never 2>/dev/null
  gpg --homedir "$HOME/k" --batch --armor --export > "$BATS_TEST_TMPDIR/key.asc"
  FINGERPRINT="$(gpg --homedir "$HOME/k" --batch --with-colons --list-keys | awk -F: '$1 == "fpr" { print $10; exit }')"
  gpgconf --homedir "$HOME/k" --kill all
}

@test "fonts are installed all together or not at all" {
  helpers fonts
  fetch_verified() { case "$1" in *Symbols*) return 1;; *) echo zip > "$3";; esac; }
  # unzip -qo <archive> -d <directory>
  unzip() { mkdir -p "$4"; echo font > "$4/$(basename "$2").ttf"; }
  capture install_nerd_fonts
  [ "$status" -eq 1 ]
  [ ! -e "$HOME/.fonts" ]
  fetch_verified() { echo zip > "$3"; }
  capture install_nerd_fonts
  [ "$status" -eq 0 ]
  [ "$(find "$HOME/.fonts" -name '*.ttf' | wc -l)" -eq 2 ]
}

@test "an apt repository is added when its key is the published one" {
  helpers apt
  make_signing_key
  download() { cp "$BATS_TEST_TMPDIR/key.asc" "$2"; }
  dpkg() { echo amd64; }
  sudo() { echo "sudo $*" >> "$CALLS"; if [ "$1" = tee ]; then cat >> "$CALLS"; fi; }
  DOTFILES_APT_UPDATED=1
  apt_add_repository example https://example.com/gpg "$FINGERPRINT" https://example.com/deb stable main
  cat "$CALLS"
  grep -qF "deb [arch=amd64 signed-by=/etc/apt/keyrings/example.asc] https://example.com/deb stable main" "$CALLS"
  [ -z "$DOTFILES_APT_UPDATED" ]
}

@test "an apt repository with another key is refused, and nothing is written as root" {
  helpers apt
  make_signing_key
  download() { cp "$BATS_TEST_TMPDIR/key.asc" "$2"; }
  sudo() { echo "sudo $*" >> "$CALLS"; }
  capture apt_add_repository example https://example.com/gpg "${FINGERPRINT//[0-9]/A}" https://example.com/deb stable main
  echo "$output"
  [ "$status" -eq 1 ]
  [ ! -s "$CALLS" ]
}

@test "an apt repository out of reach, or behind a block page, is told apart from a wrong key" {
  helpers apt
  sudo() { echo "sudo $*" >> "$CALLS"; }
  download() { return 1; }
  capture apt_add_repository example https://example.com/gpg ABCD https://example.com/deb stable main
  [ "$status" -eq "$APT_REPOSITORY_UNAVAILABLE" ]
  download() { echo "<html>blocked</html>" > "$2"; }
  capture apt_add_repository example https://example.com/gpg ABCD https://example.com/deb stable main
  [ "$status" -eq "$APT_REPOSITORY_UNAVAILABLE" ]
  [ ! -s "$CALLS" ]
}

# --- files.sh

@test "a file that is replaced is saved first, an identical one is left alone" {
  export DOTFILES_BACKUP_DIR="$HOME/saved"
  helpers files
  echo new > "$BATS_TEST_TMPDIR/src"
  echo mine > "$HOME/.rc"
  capture install_file "$BATS_TEST_TMPDIR/src" "$HOME/.rc"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.rc")" = new ]
  [ "$(cat "$HOME/saved/.rc")" = mine ]
  rm -r "$BATS_TEST_TMPDIR/home/saved"
  capture install_file "$BATS_TEST_TMPDIR/src" "$HOME/.rc"
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/saved" ]
}

# --- secrets.sh and gitconfig.sh

@test "secrets.env and .gitconfig.local are created private or carried over, never overwritten" {
  "$REPO_ROOT/setup/helpers/secrets.sh"
  [ -n "$(find "$HOME/.config/dotfiles/secrets.env" -perm 600)" ]
  echo "KEY=mine" > "$HOME/.config/dotfiles/secrets.env"
  "$REPO_ROOT/setup/helpers/secrets.sh"
  [ "$(cat "$HOME/.config/dotfiles/secrets.env")" = "KEY=mine" ]

  git config --file "$HOME/.gitconfig" user.email me@example.com
  "$REPO_ROOT/setup/helpers/gitconfig.sh" < /dev/null
  [ "$(git config --file "$HOME/.gitconfig.local" user.email)" = "me@example.com" ]
  git config --file "$HOME/.gitconfig" user.email other@example.com
  "$REPO_ROOT/setup/helpers/gitconfig.sh" < /dev/null
  [ "$(git config --file "$HOME/.gitconfig.local" user.email)" = "me@example.com" ]
}

@test "values of an old env.sh move to secrets.env" {
  mkdir -p "$HOME/.config/dotfiles"
  echo 'export VAULT_TOKEN=abc' > "$HOME/.config/dotfiles/env.sh"
  "$REPO_ROOT/setup/helpers/secrets.sh"
  grep -q 'VAULT_TOKEN=abc' "$HOME/.config/dotfiles/secrets.env"
}

# --- dotfiles.sh

@test "a failed AI agent install still registers the MCP servers, then fails the step" {
  stub claude
  stub curl 22
  PATH="$STUBS:/usr/bin:/bin" run "$REPO_ROOT/setup/helpers/dotfiles.sh"
  echo "$output"
  cat "$CALLS"
  grep -q 'claude mcp add kubernetes' "$CALLS"
  [ "$status" -eq 1 ]
}

@test "the dotfiles are installed, twice in a row without a second backup" {
  export DOTFILES_BACKUP_DIR="$HOME/saved"
  printf '#!/bin/sh\nwhile [ $# -gt 1 ]; do [ "$1" = -o ] && echo "exit 0" > "$2"; shift; done\n' > "$STUBS/curl"
  chmod 755 "$STUBS/curl"
  for _ in 1 2; do
    PATH="$STUBS:/usr/bin:/bin" run "$REPO_ROOT/setup/helpers/dotfiles.sh" < /dev/null
    echo "$output"
    [ "$status" -eq 0 ]
    [ ! -e "$HOME/saved" ]
  done
  cmp "$REPO_ROOT/dotfiles/.zshrc" "$HOME/.zshrc"
  jq -e '.permissions.deny | length > 0' "$HOME/.claude/settings.json"
}

@test "the files zsh loads have no syntax error" {
  command -v zsh > /dev/null || skip "zsh is not installed"
  for file in "$REPO_ROOT"/dotfiles/{.zshrc,.config/dotfiles/*.sh,.oh-my-zsh/*.zsh-theme}; do
    zsh -n "$file"
  done
}

# --- profiles

@test "rta comes with the full setup only, and never on top of one that is there" {
  for tool in brew mise gh curl docker; do stub "$tool"; done
  export DOTFILES_DRY_RUN=1 USER="${USER:-$(id -un)}"
  for os in osx debian; do
    base="$REPO_ROOT/setup/profiles/$os/setup-base.sh"
    rm -f "$STUBS/rta"
    PATH="$STUBS:/usr/bin:/bin" run "$base"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"mise use --global github:this-is-tobi/rta@latest"* ]]
    FULL_MODE_SETUP=false PATH="$STUBS:/usr/bin:/bin" run "$base"
    [ "$status" -eq 0 ]
    [[ "$output" != *"this-is-tobi/rta"* ]]
    stub rta
    PATH="$STUBS:/usr/bin:/bin" run "$base"
    [ "$status" -eq 0 ]
    [[ "$output" != *"this-is-tobi/rta"* ]]
  done
}

# run_debian_ai <fingerprint of the key that is served>: the Debian AI profile, with
# root, the network and the package managers replaced. A downloaded script records
# that it ran.
run_debian_ai() {
  stub mise
  printf '#!/bin/sh\necho "sudo $*" >> "%s"\nif [ "$1" = tee ]; then cat >> "%s"; fi\n' "$CALLS" "$CALLS" > "$STUBS/sudo"
  printf '#!/bin/sh\necho amd64\n' > "$STUBS/dpkg"
  printf '#!/bin/sh\necho pub:\necho fpr:::::::::%s:\n' "$1" > "$STUBS/gpg"
  cat > "$STUBS/curl" <<'STUB'
#!/bin/sh
while [ $# -gt 0 ]; do
  case "$1" in
    https://*) url="$1";;
    -o) shift; file="$1";;
  esac
  shift
done
echo "curl $url" >> "$CALLS"
[ "$file" = /dev/null ] || echo 'echo "script ran, OLLAMA_VERSION=$OLLAMA_VERSION" >> "$CALLS"' > "$file"
STUB
  chmod 755 "$STUBS"/*
  PATH="$STUBS:/usr/bin:/bin" https_proxy=http://proxy:3128 run "$REPO_ROOT/setup/profiles/debian/setup-ai.sh"
  echo "$output"
  cat "$CALLS"
}

CLAUDE_CODE_FINGERPRINT=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE

@test "claude-code comes from its signed apt repository on Debian" {
  run_debian_ai "$CLAUDE_CODE_FINGERPRINT"
  [ "$status" -eq 0 ]
  grep -qF "deb [arch=amd64 signed-by=/etc/apt/keyrings/claude-code.asc] https://downloads.claude.ai/claude-code/apt/stable stable main" "$CALLS"
  grep -qE 'apt-get .*Acquire::https::Proxy::downloads.claude.ai=http://proxy:3128 .*install -y claude-code' "$CALLS"
}

@test "claude-code is skipped, not the rest, when the repository serves another key" {
  run_debian_ai 0000000000000000000000000000000000000000
  [ "$status" -eq 0 ]
  [[ "$output" == *"Warning: claude-code could not be installed"* ]]
  run grep -E 'sudo tee|install -y claude-code' "$CALLS"
  [ "$status" -eq 1 ]
  grep -q 'ollama' "$CALLS"
}

@test "the ollama script only runs when it is the reviewed one, for a pinned version" {
  run_debian_ai "$CLAUDE_CODE_FINGERPRINT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Warning: ollama could not be installed"* ]]
  run grep 'script ran' "$CALLS"
  [ "$status" -eq 1 ]

  sha256="$(sed -n 's/^OLLAMA_INSTALL_SHA256="\(.*\)"$/\1/p' "$REPO_ROOT/setup/profiles/debian/setup-ai.sh")"
  [[ "$sha256" =~ ^[0-9a-f]{64}$ ]]
  printf '#!/bin/sh\necho "%s  $1"\n' "$sha256" > "$STUBS/sha256sum"
  run_debian_ai "$CLAUDE_CODE_FINGERPRINT"
  [ "$status" -eq 0 ]
  grep -qE 'apt-get .*install -y zstd' "$CALLS"
  version="$(sed -n 's|^curl https://github.com/ollama/ollama/releases/download/v\(.*\)/install.sh$|\1|p' "$CALLS" | tail -n 1)"
  grep -qxF "script ran, OLLAMA_VERSION=$version" "$CALLS"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

@test "claude-code and ollama are left alone when they are there, and out of the lite setup" {
  stub claude
  stub ollama
  run_debian_ai "$CLAUDE_CODE_FINGERPRINT"
  [ "$status" -eq 0 ]
  rm "$STUBS/claude" "$STUBS/ollama"
  FULL_MODE_SETUP=false run_debian_ai "$CLAUDE_CODE_FINGERPRINT"
  [ "$status" -eq 0 ]
  run grep -E 'claude|ollama' "$CALLS"
  [ "$status" -eq 1 ]
}

# --- completions.sh

@test "zsh-completions is cloned at its pinned release" {
  stub git
  PATH="$STUBS:/usr/bin:/bin" run "$REPO_ROOT/setup/helpers/completions.sh"
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qE 'git clone .*--branch [0-9]+\.[0-9]+\.[0-9]+ .*zsh-users/zsh-completions' "$CALLS"
}
