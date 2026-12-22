#!/usr/bin/env bats
# Round trips of backup/backup.sh on a throwaway $HOME: what matters is not that
# the script says it worked, but that what comes back is what went in.

load helper

BRANCHES="build/ci coverage/z dist/x feature/ok main target/y"

setup_file() {
  load helper
  local restic_bin
  restic_bin="$(mise which restic 2>/dev/null || command -v restic)"
  use_temp_home "$BATS_FILE_TMPDIR/h"
  unset RTA_DATA_DIR BACKUP_EXCLUDE_FILE RESTIC_PASSWORD_FILE RESTIC_PASSWORD_COMMAND
  # Where the script has to find restic by itself when PATH is the one of cron
  mkdir -p "$HOME/.local/bin"
  ln -s "$restic_bin" "$HOME/.local/bin/restic"
  export PATH="$HOME/.local/bin:$PATH"

  make_fixture
  export RESTIC_PASSWORD="correct horse" RESTIC_REPOSITORY="$BATS_FILE_TMPDIR/repo"
  export RESTORED="$BATS_FILE_TMPDIR/r"
  local status=0
  "$REPO_ROOT/backup/backup.sh" -i > "$BATS_FILE_TMPDIR/first-run.log" 2>&1 || status=$?
  echo "$status" > "$BATS_FILE_TMPDIR/first-run.status"
  restic restore --quiet "latest:$HOME" --target "$RESTORED" > /dev/null 2>&1 || true
}

teardown_file() {
  # Only the agent of the restored keyring
  [ ! -d "$BATS_FILE_TMPDIR/r/.gnupg" ] || gpgconf --homedir "$BATS_FILE_TMPDIR/r/.gnupg" --kill all 2>/dev/null || true
}

setup() {
  require_temp_home
}

make_fixture() {
  local project="$HOME/dev/project" keyring="$BATS_FILE_TMPDIR/k" branch
  mkdir -p "$HOME/.ssh" "$HOME/.config/dotfiles" "$project"
  chmod 700 "$HOME/.ssh"
  echo "PLAINTEXT-MARKER-a1b2c3" > "$HOME/.ssh/id_test"
  chmod 600 "$HOME/.ssh/id_test"
  echo "notes" > "$HOME/.ssh/notes.log"
  # Not created in ~/.gnupg, the default keyring: on Linux its agent is found by user
  # (/run/user/<uid>), whatever $HOME is. The one systemd runs for the real home would
  # answer, and keep the private key.
  mkdir -m 700 "$keyring"
  gpg --homedir "$keyring" --batch --quiet --passphrase '' --quick-gen-key "Test <test@example.com>" default default never 2>/dev/null
  gpgconf --homedir "$keyring" --kill all
  mv "$keyring" "$HOME/.gnupg"

  git init --quiet -b main "$project"
  git -C "$project" config user.name test
  git -C "$project" config user.email test@example.com
  mkdir -p "$project/bin" "$project/build" "$project/dist" "$project/node_modules/dep" "$project/empty"
  printf '#!/bin/sh\necho ok\n' > "$project/bin/run.sh"
  chmod 755 "$project/bin/run.sh"
  ln -s bin/run.sh "$project/link.sh"
  echo "tracked" > "$project/build/Dockerfile"
  echo "tracked" > "$project/dist/index.js"
  echo "tracked" > "$project/fixture.log"
  echo "node_modules/" > "$project/.gitignore"
  echo "dependency" > "$project/node_modules/dep/index.js"
  git -C "$project" add -A
  git -C "$project" commit --quiet --no-gpg-sign -m init
  for branch in $BRANCHES; do
    [ "$branch" = main ] || git -C "$project" branch "$branch"
  done
  printf '#!/bin/sh\nexit 0\n' > "$project/.git/hooks/pre-commit"
  chmod 755 "$project/.git/hooks/pre-commit"
  ln -s /nonexistent "$project/.git/dangling"
  ln -s .. "$project/.git/parent"

  mkdir -p "$HOME/dev/backup_tools" "$HOME/dev/backup_2026-10-10T13-26-17" "$HOME/dev/rust/target"
  echo "mine" > "$HOME/dev/backup_tools/important.sh"
  echo "old copy" > "$HOME/dev/backup_2026-10-10T13-26-17/old"
  printf 'Signature: 8a477f597d28d172789f06886806bc55\n' > "$HOME/dev/rust/target/CACHEDIR.TAG"
  echo "object" > "$HOME/dev/rust/target/object.o"
}

# A repository of its own, for the tests that change one
new_repository() {
  export RESTIC_REPOSITORY="$BATS_TEST_TMPDIR/repo"
  restic init --quiet
}

snapshot_count() {
  restic snapshots --json "$@" | jq length
}

@test "a complete backup exits 0" {
  cat "$BATS_FILE_TMPDIR/first-run.log"
  [ "$(cat "$BATS_FILE_TMPDIR/first-run.status")" -eq 0 ]
}

@test "every git branch comes back, whatever its name" {
  run git -C "$RESTORED/dev/project" for-each-ref --format='%(refname:short)' refs/heads
  [ "$(echo $output)" = "$BRANCHES" ]
}

@test "a restored repository is identical to the original" {
  run git -C "$RESTORED/dev/project" status --short
  echo "$output"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "scripts and git hooks stay executable, and keys private" {
  [ -x "$RESTORED/dev/project/bin/run.sh" ]
  [ -x "$RESTORED/dev/project/.git/hooks/pre-commit" ]
  [ -n "$(find "$RESTORED/.ssh/id_test" -perm 600)" ]
  [ -n "$(find "$RESTORED/.ssh" -maxdepth 0 -perm 700)" ]
}

@test "symlinks stay symlinks, even dangling or pointing to a parent" {
  [ "$(readlink "$RESTORED/dev/project/link.sh")" = "bin/run.sh" ]
  [ "$(readlink "$RESTORED/dev/project/.git/dangling")" = "/nonexistent" ]
  [ "$(readlink "$RESTORED/dev/project/.git/parent")" = ".." ]
}

@test "empty directories and folders named backup_* are kept" {
  [ -d "$RESTORED/dev/project/empty" ]
  [ -f "$RESTORED/dev/backup_tools/important.sh" ]
}

@test "log files are kept" {
  [ -f "$RESTORED/.ssh/notes.log" ]
}

@test "dependencies, tagged caches and old plain backups are skipped" {
  [ -d "$RESTORED/dev/project" ]
  [ ! -e "$RESTORED/dev/project/node_modules" ]
  [ ! -e "$RESTORED/dev/rust/target/object.o" ]
  [ ! -e "$RESTORED/dev/backup_2026-10-10T13-26-17" ]
}

@test "the gpg key works from the restored keyring" {
  run gpg --homedir "$RESTORED/.gnupg" --batch --local-user test@example.com --clearsign <<< "hello"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "nothing readable is written to the repository" {
  [ -f "$RESTIC_REPOSITORY/config" ]
  run grep -r "PLAINTEXT-MARKER" "$RESTIC_REPOSITORY"
  [ "$status" -eq 1 ]
}

@test "restic is found with the PATH of cron and launchd" {
  run env -i HOME="$HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin RESTIC_PASSWORD="$RESTIC_PASSWORD" \
    "$REPO_ROOT/backup/backup.sh" -o "$RESTIC_REPOSITORY"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "the per-system entry points run the same backup" {
  for name in osx debian; do
    run "$REPO_ROOT/backup/backup-$name.sh"
    echo "$output"
    [ "$status" -eq 0 ]
  done
}

@test "settings come from backup.env" {
  export RESTIC_REPOSITORY="$BATS_TEST_TMPDIR/from-file"
  use_temp_home "$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME/.config/dotfiles"
  printf 'RESTIC_REPOSITORY="%s"\nRESTIC_PASSWORD="from the file"\n' "$RESTIC_REPOSITORY" > "$HOME/.config/dotfiles/backup.env"
  run env -u RESTIC_PASSWORD -u RESTIC_REPOSITORY "$REPO_ROOT/backup/backup.sh" -i
  echo "$output"
  [ "$status" -eq 0 ]
  RESTIC_PASSWORD="from the file" run snapshot_count
  [ "$output" -eq 1 ]
}

@test "an unknown flag or a missing exclude file exits 1" {
  run "$REPO_ROOT/backup/backup.sh" -Z
  [ "$status" -eq 1 ]
  run "$REPO_ROOT/backup/backup.sh" -x /nonexistent
  [ "$status" -eq 1 ]
  [[ "$output" == *"exclude file not found"* ]]
}

@test "no repository or no password exits 1 and says what to set" {
  run env -u RESTIC_REPOSITORY "$REPO_ROOT/backup/backup.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"RESTIC_REPOSITORY"* ]]
  run env -u RESTIC_PASSWORD "$REPO_ROOT/backup/backup.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"RESTIC_PASSWORD_COMMAND"* ]]
}

@test "a repository that does not exist is only created with -i" {
  run "$REPO_ROOT/backup/backup.sh" -o "$BATS_TEST_TMPDIR/unmounted"
  [ "$status" -eq 1 ]
  [[ "$output" == *"-i"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/unmounted" ]
  run "$REPO_ROOT/backup/backup.sh" -n -i -o "$BATS_TEST_TMPDIR/unmounted"
  [ "$status" -eq 1 ]
  [ ! -e "$BATS_TEST_TMPDIR/unmounted" ]
}

@test "a wrong password exits 1" {
  run env RESTIC_PASSWORD=wrong "$REPO_ROOT/backup/backup.sh"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"password"* ]]
}

@test "a dry run lists the files and writes no snapshot" {
  new_repository
  run "$REPO_ROOT/backup/backup.sh" -n
  [ "$status" -eq 0 ]
  [[ "$output" == *"id_test"* ]]
  [ "$(snapshot_count)" -eq 0 ]
}

@test "extra excludes and a repository inside a source are left out" {
  export RESTIC_REPOSITORY="$HOME/dev/restic-repo"
  echo "backup_tools" > "$BATS_TEST_TMPDIR/excludes"
  run "$REPO_ROOT/backup/backup.sh" -i -x "$BATS_TEST_TMPDIR/excludes"
  echo "$output"
  [ "$status" -eq 0 ]
  run restic ls latest
  [[ "$output" == *"dev/project"* ]]
  [[ "$output" != *"backup_tools"* ]]
  [[ "$output" != *"restic-repo/config"* ]]
}

@test "an unreadable file makes the backup incomplete: exit 2, and nothing is pruned" {
  [ "$(id -u)" -ne 0 ] || skip "root reads everything"
  new_repository
  for hour in 10 11 12; do
    restic backup --quiet --host "$(scutil --get LocalHostName 2>/dev/null || hostname)" --tag dotfiles \
      --time "2025-01-01 $hour:00:00" "$HOME/.ssh"
  done
  chmod 000 "$HOME/.ssh/notes.log"
  run "$REPO_ROOT/backup/backup.sh"
  chmod 600 "$HOME/.ssh/notes.log"
  echo "$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"incomplete"* ]]
  [ "$(snapshot_count)" -eq 4 ]
}

@test "snapshots carry a machine name that does not change with the network" {
  local expected
  expected="$(scutil --get LocalHostName 2>/dev/null || hostname)"
  run restic snapshots --json latest
  [ "$(jq -r '.[0].hostname' <<< "$output")" = "$expected" ]
}

@test "retention thins out this machine's snapshots, never the others or the last ones" {
  new_repository
  local machine
  machine="$(scutil --get LocalHostName 2>/dev/null || hostname)"
  for hour in 10 11 12; do
    restic backup --quiet --host "$machine" --tag dotfiles --time "2025-01-01 $hour:00:00" "$HOME/.ssh"
    restic backup --quiet --host "$machine" --tag unrelated --time "2025-01-01 $hour:00:00" "$HOME/.ssh"
    restic backup --quiet --host elsewhere --tag dotfiles --time "2025-01-01 $hour:00:00" "$HOME/.ssh"
  done
  run "$REPO_ROOT/backup/backup.sh"
  echo "$output"
  [ "$status" -eq 0 ]
  # The one of 11:00 goes: 12:00 is the last of its day, and restic keeps the oldest
  run jq -r '.[].time[11:16]' <<< "$(restic snapshots --json --host "$machine" --tag dotfiles)"
  [ "${lines[0]} ${lines[1]}" = "10:00 12:00" ]
  [ "${#lines[@]}" -eq 3 ]
  [ "$(snapshot_count --tag unrelated)" -eq 3 ]
  [ "$(snapshot_count --host elsewhere)" -eq 3 ]
}

@test "-c passes on a sound repository and reports a damaged one" {
  new_repository
  run "$REPO_ROOT/backup/backup.sh" -c
  echo "$output"
  [ "$status" -eq 0 ]
  # One data file goes missing, as after a disk error or a partial sync
  local pack
  pack="$(find "$BATS_TEST_TMPDIR/repo/data" -type f | head -n 1)"
  mv "$pack" "$BATS_TEST_TMPDIR/lost"
  run "$REPO_ROOT/backup/backup.sh" -c
  echo "$output"
  [ "$status" -eq 2 ]
}

@test "a source that is a symlink is saved with what it points to" {
  mkdir -p "$BATS_TEST_TMPDIR/volume/project"
  echo "on another volume" > "$BATS_TEST_TMPDIR/volume/project/file"
  mkdir "$BATS_TEST_TMPDIR/home"
  ln -s "$BATS_TEST_TMPDIR/volume" "$BATS_TEST_TMPDIR/home/dev"
  HOME="$BATS_TEST_TMPDIR/home" RESTIC_REPOSITORY="$BATS_TEST_TMPDIR/repo" run "$REPO_ROOT/backup/backup.sh" -i
  [ "$status" -eq 0 ]
  restic -r "$BATS_TEST_TMPDIR/repo" ls latest | grep -q '/volume/project/file$'
  restic -r "$BATS_TEST_TMPDIR/repo" ls latest | grep -q '/home/dev$'
}

@test "a backup killed halfway does not block the next ones" {
  local repo="$BATS_TEST_TMPDIR/repo" pid
  restic init --quiet -r "$repo"
  mkfifo "$BATS_TEST_TMPDIR/never-ends"
  restic -r "$repo" backup --quiet --stdin < "$BATS_TEST_TMPDIR/never-ends" 3>&- &
  pid=$!
  exec 9> "$BATS_TEST_TMPDIR/never-ends"
  for _ in $(seq 50); do
    [ -z "$(ls "$repo/locks")" ] || break
    sleep 0.1
  done
  kill -9 "$pid"
  wait "$pid" || true
  exec 9>&-
  [ -n "$(ls "$repo/locks")" ]
  RESTIC_REPOSITORY="$repo" run "$REPO_ROOT/backup/backup.sh"
  echo "$output"
  [ "$status" -eq 0 ]
  [ -z "$(ls "$repo/locks")" ]
}
