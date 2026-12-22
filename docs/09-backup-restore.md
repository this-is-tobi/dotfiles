# Backup & Restore

The backup scripts save what the setup cannot bring back (credentials, local configuration, projects) to an encrypted [restic](https://restic.net) repository: a directory on another drive, a server, or any cloud storage.

- **Encrypted**: nothing in the repository can be read without its password, file names included.
- **Incremental**: each run is a complete snapshot, but only what changed is stored.
- **Faithful**: permissions, symbolic links and git repositories come back as they were.

> **Keep the password of the repository off the machine**, in a password manager. Nobody can read the backups without it, and the machine that holds it is the one you may lose.

## Quick Start

The base profile installs restic and rclone (restic is left out with `-l`; `brew install restic` or `mise use --global restic` adds it).

1. **Choose a password** and store it, on the machine and in your password manager:
```sh
# macOS: in the keychain, asks for the password
security add-generic-password -a "$USER" -s restic -w

# Linux: in a private file, type the password then Ctrl-D
(umask 077 && mkdir -p ~/.config/restic && cat > ~/.config/restic/password)
```

2. **Write the settings.** Open the file and set `RESTIC_REPOSITORY`, and `RESTIC_PASSWORD_COMMAND` (macOS) or `RESTIC_PASSWORD_FILE` (Linux):
```sh
install -m 600 ~/.config/dotfiles/backup.env.example ~/.config/dotfiles/backup.env
```

3. **Create the repository and run the first backup:**
```sh
./backup/backup-osx.sh -i      # macOS
./backup/backup-debian.sh -i   # Debian/Ubuntu
```

4. **Check that you can restore**, then [schedule the next ones](#scheduled-backups):
```sh
set -a; . ~/.config/dotfiles/backup.env; set +a
restic restore "latest:$HOME/.config" --target /tmp/restore-test && ls -A /tmp/restore-test
```

## Backup Scripts

`backup-osx.sh` and `backup-debian.sh` are entry points to `backup/backup.sh`, which can also be run directly: it picks the system from `uname`. They have the same options:

| Flag      | Description                                                                                                                       |
| --------- | --------------------------------------------------------------------------------------------------------------------------------- |
| `-c`      | Check the repository after the backup, and read back 5% of its data                                                               |
| `-f`      | Full backup: also save Desktop, Documents, Downloads, Music, Pictures, and Movies (macOS) or Videos (Linux)                        |
| `-i`      | Create the repository when it does not exist yet                                                                                  |
| `-n`      | Dry run: list what would be saved without saving anything                                                                         |
| `-o REPO` | Repository to use, instead of `RESTIC_REPOSITORY`                                                                                 |
| `-x FILE` | File of extra exclude patterns, instead of `BACKUP_EXCLUDE_FILE`                                                                  |
| `-h`      | Print the help                                                                                                                    |

Without `-i`, a repository that is not there is an error. Otherwise a drive that is not mounted would silently start a new backup inside its empty mount point.

| Exit status | Meaning                                                                                                                      |
| ----------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `0`         | Everything was saved                                                                                                         |
| `1`         | Nothing was saved: unknown flag, missing setting, wrong password, repository out of reach                                    |
| `2`         | A snapshot was written, but files are missing from it (listed in the output), or old snapshots could not be removed, or `-c` found the repository damaged |

### Settings

`~/.config/dotfiles/backup.env` is read by manual and scheduled runs alike. Every [variable of restic](https://restic.readthedocs.io/en/stable/040_backup.html#environment-variables) works there.

| Variable                                           | Description                                                              |
| -------------------------------------------------- | ------------------------------------------------------------------------ |
| `RESTIC_REPOSITORY`                                | Where the backups go                                                     |
| `RESTIC_PASSWORD_COMMAND` / `RESTIC_PASSWORD_FILE` | A command that prints the password, or a private file that holds it      |
| `BACKUP_EXCLUDE_FILE`                              | More patterns to leave out, for what is specific to this machine         |

Examples of repositories:
```sh
RESTIC_REPOSITORY=/Volumes/Backup/restic            # an external drive or a mounted share
RESTIC_REPOSITORY=sftp:you@server:backups/restic    # a server, over SSH
RESTIC_REPOSITORY=rclone:<remote>:<bucket>/restic   # anything rclone supports
```

restic encrypts before it sends, so the remote does not have to be trusted with the content, and an rclone `crypt` remote is not needed.

## What Gets Backed Up

A source that does not exist is skipped, and one that is a symbolic link is saved with what it points to. The list is `SOURCES` in `backup/backup.sh`.

- **Credentials**: `.aws`, `.docker`, `.gnupg`, `.kube`, `.mc`, `.netrc`, `.npmrc`, `.ssh`, `.terraform.d`, `.tsh`
- **Configuration**: `.config` (which holds `dotfiles/secrets.env`), `.gitconfig`, `.gitconfig.local`, `.zshrc`, `.zshrc.local`, `.zsh_history`, `/etc/hosts`, `/etc/resolv.conf`
- **AI tools**: `.claude` and `.claude.json`, `.continue`, `.copilot`
- **Projects**: `~/dev`
- **Applications** (macOS; under `.config` on Linux): the Brave profile and the user settings of VS Code
- **[rta](https://github.com/this-is-tobi/rta) store**, when there is one: `kv.age` and `kv.recipients`. The key that `rta kv init --generate` creates, `~/.config/rta/kv.identity`, has no passphrase and is saved with `.config`, so whoever can read the backup can open the store. See [Keeping secrets in rta](07-ai.md#keeping-secrets-in-rta-optional) for keys that have one.

**Left out**, see `backup/excludes.txt`: dependencies (`node_modules`, `.venv`, `.terraform`, ...), generated output with a name of its own (`.next`, `.turbo`, ...), caches, and directories that carry a `CACHEDIR.TAG` file (cargo's `target`, pytest, mypy, ruff). Directories named `build`, `dist`, `target` or `coverage` **are saved**: projects keep files of their own under these names. When one is large on your machine, leave it out with your own file, one [restic pattern](https://restic.readthedocs.io/en/stable/040_backup.html#excluding-files) per line:

```sh
echo "$HOME/dev/some-project/build" >> ~/.config/dotfiles/backup-excludes.txt
echo 'BACKUP_EXCLUDE_FILE=$HOME/.config/dotfiles/backup-excludes.txt' >> ~/.config/dotfiles/backup.env
```

**Not saved**: installed packages (the setup brings them back, `brew bundle dump` or `apt-mark showmanual` list what you added by hand), `~/.oh-my-zsh`, and anything outside the list above.

### Retention

After a complete backup, the script keeps the last snapshot of each of the 7 last days, 5 last weeks and 12 last months that have one, and removes the others. These are numbers of snapshots, not ages: a machine that stays off for a year still has all its backups. Only snapshots made by this script on this machine are concerned, and nothing is removed after an incomplete backup.

## Scheduled Backups

Run the following from the root of the repository. Both schedules catch up on a run that was missed because the machine was asleep or off.

### macOS (launchd)

Every day at noon, with a notification when a backup fails:

```sh
cat > ~/Library/LaunchAgents/dotfiles-backup.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>dotfiles-backup</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/sh</string>
        <string>-c</string>
        <string>'$PWD/backup/backup-osx.sh' || osascript -e 'display notification "See ~/Library/Logs/dotfiles-backup.log" with title "Backup failed"'</string>
    </array>
    <key>StartCalendarInterval</key>
    <dict>
        <key>Hour</key>
        <integer>12</integer>
        <key>Minute</key>
        <integer>0</integer>
    </dict>
    <key>StandardOutPath</key>
    <string>$HOME/Library/Logs/dotfiles-backup.log</string>
    <key>StandardErrorPath</key>
    <string>$HOME/Library/Logs/dotfiles-backup.log</string>
</dict>
</plist>
EOF
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/dotfiles-backup.plist
```

Run it once now, and answer the questions macOS may ask (access to the keychain item, to a removable drive):
```sh
launchctl kickstart "gui/$(id -u)/dotfiles-backup"
tail -f ~/Library/Logs/dotfiles-backup.log
```

With `-f`, macOS also protects Desktop, Documents and Downloads: files it does not let the script read make the backup incomplete. To remove the schedule: `launchctl bootout "gui/$(id -u)/dotfiles-backup"`, then delete the plist.

### Linux (systemd)

Every day, as your user:

```sh
mkdir -p ~/.config/systemd/user
cat > ~/.config/systemd/user/dotfiles-backup.service <<EOF
[Unit]
Description=Backup of the credentials, configuration and projects

[Service]
Type=oneshot
ExecStart="$PWD/backup/backup-debian.sh"
EOF
cat > ~/.config/systemd/user/dotfiles-backup.timer <<EOF
[Unit]
Description=Daily backup

[Timer]
OnCalendar=daily
Persistent=true

[Install]
WantedBy=timers.target
EOF
systemctl --user daemon-reload
systemctl --user enable --now dotfiles-backup.timer
loginctl enable-linger   # also run it when you are not logged in
```

Run it once now with `systemctl --user start dotfiles-backup.service`. Failed runs show up in `systemctl --user --failed`, and the output is in `journalctl --user -u dotfiles-backup`.

## Restoring

Every command below needs the location of the repository. On a machine that has the settings:
```sh
set -a; . ~/.config/dotfiles/backup.env; set +a
```
On a new one, install restic (and rclone for an `rclone:` repository, whose remote has to be created again with `rclone config`), then set it by hand. restic asks for the password:
```sh
export RESTIC_REPOSITORY=/Volumes/Backup/restic
```

### Files

```sh
restic snapshots                                  # the backups, with their date and machine
restic find '*.gitconfig.local'                   # which ones hold a file
restic diff <snapshot> <snapshot>                 # what changed between two of them

# One directory, somewhere else than the original
restic restore "latest:$HOME/dev/my-project" --target ~/restored/my-project

# One directory as it was on a given day, back in place. Newer files are kept,
# files that differ are overwritten: add --dry-run --verbose=2 to see them first
restic restore "<snapshot>:$HOME/.kube" --target ~/.kube
```

`latest` is the last snapshot of any machine: add `--host <name>` when several of them use the repository.

### A New Machine

1. **Restore everything next to your home directory**, with the path it had on the old machine (see `restic snapshots`):
```sh
restic restore latest:/Users/you --target ~/restored
```

2. **Put your local files in place before the setup.** It never overwrites them, and does not ask for your git identity when `~/.gitconfig.local` is there:
```sh
mkdir -p ~/.config/dotfiles
for f in .gitconfig.local .zshrc.local .zsh_history .config/dotfiles/secrets.env .config/dotfiles/backup.env; do
  if [ -f ~/restored/"$f" ]; then cp -p ~/restored/"$f" ~/"$f"; fi
done
```

3. **Run the setup** with your profiles:
```sh
git clone https://github.com/this-is-tobi/dotfiles.git && cd dotfiles
./setup/setup-osx.sh -p base,devops,js -d -c
```

4. **Restore the credentials and your projects.** Permissions come along:
```sh
for d in .aws .docker .gnupg .kube .mc .ssh .terraform.d .tsh dev; do
  if [ -d ~/restored/"$d" ]; then mkdir -p ~/"$d" && cp -Rp ~/restored/"$d"/. ~/"$d"/; fi
done
for f in .netrc .npmrc; do
  if [ -f ~/restored/"$f" ]; then cp -p ~/restored/"$f" ~/"$f"; fi
done
```

5. **Pick what you customized** in `~/restored/.config`, `~/restored/.claude` (the conversations are in `projects/`) and, on macOS, `~/restored/Library/Application Support`. Copying the whole `.config` back would replace what the setup just installed with older versions.

6. **Restore the rta store**, if you use one. What opens it is your SSH key (step 4) or `~/restored/.config/rta/kv.identity`:
```sh
mkdir -p -m 700 ~/.local/share/rta && cp -p ~/restored/.local/share/rta/kv.* ~/.local/share/rta/
```

7. **Delete the copy** once everything is in place, it holds your credentials in clear: `rm -rf ~/restored`.

Projects come back without their dependencies: reinstall them (`npm ci`, `uv sync`, ...).

## Good Practice

- **Keep two repositories in different places**, for instance an external drive for the scheduled backups, and a remote you run now and then with `-o`: `./backup/backup-osx.sh -o rclone:<remote>:<bucket>/restic`. One disk, one theft or one mistake must not take both. When they have different passwords, set `RESTIC_PASSWORD_COMMAND` as well.
- **Do not copy a repository with `rclone sync`**: it also copies its damage and its deletions. Back up to each one instead.
- **Run `-c` now and then**, and restore a file: a backup that was never restored is a guess.
- **Turn on object lock or versioning** on a cloud bucket, when it has it, so that whoever steals this machine's credentials cannot erase the backups with them.
- **Do not commit a backup to git**, and keep the disk itself encrypted (FileVault, LUKS): the password of the repository is on it.

### Backups Made Before restic

Earlier versions of the scripts wrote plain copies, in `backup_<date>` directories. **They are not encrypted**: they hold your keys and tokens in clear, along with an export of your GPG private key. They also left out git branches whose name starts with `build/`, `dist/`, `target/` or `coverage/`, so check a repository restored from one of them against its remote. Once a new backup is done and tested, delete them. Even older versions left the GPG export in `~/.gnupg/backup`, which is still saved with the keyring: delete that directory too.

GPG keys are no longer exported to separate files. The keyring is in the backup, and works as soon as `~/.gnupg` is restored. For a copy to keep elsewhere: `gpg --export-secret-keys --armor <key id>`.

## Troubleshooting

**`there is no repository at ...`**: the drive is not mounted, or `RESTIC_REPOSITORY` is wrong. For the very first backup, add `-i`.

**`could not open the repository`**: read restic's message above it. With a wrong password, check what the command prints for the right item (`security find-generic-password -s restic -w` on macOS).

**`Backup incomplete`**: the files listed could not be read, usually because they belong to another user, or because macOS protects them. Everything else is saved. Fix them, or leave them out with your exclude file.

**`repository is already locked`**: another run is still working, on this machine or another one. The script waits up to 10 minutes, and removes the locks of runs that were killed. `restic unlock` does it by hand.

**A scheduled run fails but a manual one works**: read the log (see [Scheduled Backups](#scheduled-backups)). A scheduled run does not load your shell, so what it needs has to be in `backup.env`, not in `~/.zshrc`.

**The first backup is slow or large**: list what it holds with `-n`, and leave the largest generated directories out.
