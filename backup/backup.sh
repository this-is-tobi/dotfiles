#!/bin/bash
set -euo pipefail

# Back up this machine to an encrypted restic repository. The settings come from
# ~/.config/dotfiles/backup.env, see backup.env.example.

# A repository created here is private to the user
umask 077

# Colorize terminal
red='\e[0;31m'
no_color='\033[0m'

fail() {
  printf "${red}Error:${no_color} %s\n" "$1" >&2
  exit 1
}

# Operating system. backup-osx.sh and backup-debian.sh set it; run on its own,
# the script picks it from uname. It decides which home directories -f adds and
# where the desktop applications keep their data.
if [ -z "${BACKUP_OS:-}" ]; then
  case "$(uname -s)" in
    Darwin) BACKUP_OS="osx";;
    Linux) BACKUP_OS="debian";;
  esac
fi
case "${BACKUP_OS:-}" in
  osx)
    FULL_HOME_DIRS=(Desktop Documents Downloads Movies Music Pictures)
    APPLICATION_DATA=(
      "$HOME/Library/Application Support/BraveSoftware/Brave-Browser/Default"
      "$HOME/Library/Application Support/Code/User"
    )
    ;;
  debian)
    FULL_HOME_DIRS=(Desktop Documents Downloads Music Pictures Videos)
    # Everything is under ~/.config
    APPLICATION_DATA=()
    ;;
  *)
    fail "unsupported system '${BACKUP_OS:-$(uname -s)}': set BACKUP_OS to osx or debian";;
esac

# The part of a machine that the setup does not bring back. A source that does
# not exist is skipped.
SOURCES=(
  /etc/hosts
  /etc/resolv.conf
  "$HOME/.aws"
  "$HOME/.claude"
  "$HOME/.claude.json"
  "$HOME/.config"
  "$HOME/.continue"
  "$HOME/.copilot"
  "$HOME/.docker"
  "$HOME/.gitconfig"
  "$HOME/.gitconfig.local"
  "$HOME/.gnupg"
  "$HOME/.kube"
  "$HOME/.mc"
  "$HOME/.netrc"
  "$HOME/.npmrc"
  "$HOME/.ssh"
  "$HOME/.terraform.d"
  "$HOME/.tsh"
  "$HOME/.zsh_history"
  "$HOME/.zshrc"
  "$HOME/.zshrc.local"
  "$HOME/dev"
)
# The rta secrets store: the encrypted file and who can open it, the rest of its
# directory can be rebuilt
RTA_DATA="${RTA_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/rta}"
SOURCES+=("$RTA_DATA/kv.age" "$RTA_DATA/kv.recipients")
SOURCES+=(${APPLICATION_DATA[@]+"${APPLICATION_DATA[@]}"})

# Snapshots to keep, applied after each complete backup. These are numbers of
# snapshots, not ages: however old it is, the last backup is never removed.
RETENTION=(--keep-daily 7 --keep-weekly 5 --keep-monthly 12)

EXCLUDES_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/excludes.txt"
SETTINGS_FILE="$HOME/.config/dotfiles/backup.env"
if [ -r "$SETTINGS_FILE" ]; then
  set -a
  # shellcheck disable=SC1090
  . "$SETTINGS_FILE"
  set +a
fi

CHECK="false"
DRY_RUN="false"
INIT="false"
TAGS="dotfiles"

print_help() {
  cat <<HELP

Back up the dotfiles, credentials, configuration and projects (~/dev) of this machine
to an encrypted restic repository. Settings are read from ~/.config/dotfiles/backup.env.

Following flags are available:

  -c    Check the repository after the backup, and read back 5% of its data.

  -f    Also back up ${FULL_HOME_DIRS[*]}.

  -i    Create the repository when it does not exist yet.

  -n    Dry run: list what would be saved without saving anything.

  -o    Repository to use: a directory or any restic location.
        Default is the RESTIC_REPOSITORY variable.

  -x    File of extra exclude patterns, one per line (e.g. 'ci/act/docker').
        Default is the BACKUP_EXCLUDE_FILE variable.

  -h    Print script help.

Exit status: 0 when everything was saved, 2 when a snapshot was written but something is
missing from it or the repository needs attention, 1 when nothing was saved.

HELP
}

# Parse options
while getopts cfhino:x: flag; do
  case "${flag}" in
    c)
      CHECK="true";;
    f)
      TAGS="dotfiles,full"
      for dir in "${FULL_HOME_DIRS[@]}"; do
        SOURCES+=("$HOME/$dir")
      done;;
    i)
      INIT="true";;
    n)
      DRY_RUN="true";;
    o)
      RESTIC_REPOSITORY="${OPTARG}";;
    x)
      BACKUP_EXCLUDE_FILE="${OPTARG}";;
    h)
      print_help
      exit 0;;
    *)
      print_help >&2
      exit 1;;
  esac
done

if [ -n "${BACKUP_EXCLUDE_FILE:-}" ] && [ ! -f "$BACKUP_EXCLUDE_FILE" ]; then
  fail "exclude file not found: $BACKUP_EXCLUDE_FILE"
fi
if [ -z "${RESTIC_REPOSITORY:-}" ]; then
  fail "no repository to back up to: set RESTIC_REPOSITORY in $SETTINGS_FILE, or use -o"
fi
if [ -z "${RESTIC_PASSWORD:-}${RESTIC_PASSWORD_FILE:-}${RESTIC_PASSWORD_COMMAND:-}" ]; then
  fail "no password for the repository: set RESTIC_PASSWORD_COMMAND or RESTIC_PASSWORD_FILE in $SETTINGS_FILE"
fi
export RESTIC_REPOSITORY

# cron, launchd and systemd start with a PATH that has neither Homebrew nor mise,
# and restic needs rclone on it for a "rclone:" repository
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$HOME/.local/share/mise/shims"
command -v restic >/dev/null 2>&1 \
  || fail "restic is not installed: the base profile has it (without -l), or run 'brew install restic' or 'mise use --global restic'"

# The location of a REST server may hold a login
repository_name="$(printf '%s' "$RESTIC_REPOSITORY" | sed 's#//[^/@]*@#//***@#')"
printf "\nBackup to ${red}%s${no_color}\n\n" "$repository_name"

# A repository is only created on request: when the drive is not mounted, a new one
# would otherwise silently start in the empty mount point.
status=0
restic cat config > /dev/null || status=$?
case "$status" in
  0) ;;
  10)
    if [ "$INIT" = "false" ] || [ "$DRY_RUN" = "true" ]; then
      fail "there is no repository at $repository_name. Is the drive mounted? To create it, run once with -i (and without -n)"
    fi
    restic init || fail "could not create the repository"
    printf "\n${red}Keep a copy of the password off this machine:${no_color} the backups cannot be read without it.\n\n";;
  *)
    fail "could not open the repository (see above): wrong password, or location out of reach";;
esac

# A run that was killed (power loss, a drive pulled out) leaves its lock behind. This
# removes the locks of processes that are gone, never the one of a running backup.
restic unlock --quiet || true

# The name snapshots are filed under. On macOS the hostname can come from the network
# and change with it, which would start a new series of snapshots each time.
machine="$(scutil --get LocalHostName 2>/dev/null || hostname)"

BACKUP_ARGS=(
  --host "$machine"
  --tag "$TAGS"
  # Compare with the last snapshot of the same kind, also when a source appeared since
  --group-by "host,tags"
  # Another machine may be working on the repository
  --retry-lock 10m
  --exclude-caches
  --exclude-file "$EXCLUDES_FILE"
)
[ -z "${BACKUP_EXCLUDE_FILE:-}" ] || BACKUP_ARGS+=(--exclude-file "$BACKUP_EXCLUDE_FILE")
# A repository inside a source must not back itself up
[ ! -d "$RESTIC_REPOSITORY" ] || BACKUP_ARGS+=(--exclude "$(cd "$RESTIC_REPOSITORY" && pwd)")
[ "$DRY_RUN" = "false" ] || BACKUP_ARGS+=(--dry-run --verbose=2)

EXISTING_SOURCES=()
for src in "${SOURCES[@]}"; do
  [ -e "$src" ] || continue
  EXISTING_SOURCES+=("$src")
  # restic saves a symlink as a symlink: add what it points to
  [ ! -L "$src" ] || EXISTING_SOURCES+=("$(readlink -f "$src")")
done

# restic exits with 3 when it wrote a snapshot without some files it could not read
status=0
restic backup "${BACKUP_ARGS[@]}" "${EXISTING_SOURCES[@]}" || status=$?
case "$status" in
  0) ;;
  3)
    printf "\n${red}Backup incomplete:${no_color} the files listed above could not be read. Older snapshots are all kept.\n" >&2
    exit 2;;
  *)
    fail "nothing was saved (see above)";;
esac

if [ "$DRY_RUN" = "true" ]; then
  printf "\n${red}Dry run complete.${no_color} Nothing was saved.\n"
  exit 0
fi

# Only the snapshots of this script and machine, a repository can hold others
if ! restic forget --quiet --host "$machine" --tag dotfiles --group-by "host,tags" --retry-lock 10m \
  "${RETENTION[@]}" --prune; then
  printf "\n${red}Warning:${no_color} the backup is saved, but old snapshots could not be removed (see above).\n" >&2
  status=2
fi

if [ "$CHECK" = "true" ] && ! restic check --read-data-subset=5%; then
  printf "\n${red}Warning:${no_color} the repository is damaged (see above and https://restic.readthedocs.io/en/stable/077_troubleshooting.html).\n" >&2
  status=2
fi

[ "$status" -ne 0 ] || printf "\n${red}Backup complete.${no_color}\n"
exit "$status"
