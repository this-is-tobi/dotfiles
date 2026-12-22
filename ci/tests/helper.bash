# Shared by the bats files of this directory.

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)"
export REPO_ROOT

# use_temp_home <directory>: point $HOME at a new directory inside bats' own
# temporary directory, so that nothing here reads or writes the home of whoever
# runs the tests. bats removes that directory itself at the end of the run: no
# test may delete a home directory.
use_temp_home() {
  local name
  mkdir -p "$1"
  # Variables that lead back to the real home (ZSH, GNUPGHOME, ...), or to the tools
  # and settings of the mise that runs the tests
  for name in $(compgen -e); do
    case "$name" in
      PATH | PWD | OLDPWD | TMPDIR | HOME | REPO_ROOT | BATS_*) ;;
      MISE_*) unset "$name";;
      *) if [[ "${!name}" == "$HOME"/* ]]; then unset "$name"; fi;;
    esac
  done
  # Not resolved with pwd -P: gpg-agent puts its sockets in there, macOS limits a
  # socket path to 104 characters, and the resolved path is longer (/private/var).
  export HOME="$1" GIT_CONFIG_NOSYSTEM=1
  require_temp_home
}

# require_temp_home: fail unless $HOME is inside bats' temporary directory. Call
# it from setup(), before a test touches anything under $HOME.
require_temp_home() {
  case "$HOME" in
    "${BATS_RUN_TMPDIR:?}"/*) ;;
    *)
      echo "refusing to run: HOME is $HOME, not a temporary directory" >&2
      return 1;;
  esac
}
