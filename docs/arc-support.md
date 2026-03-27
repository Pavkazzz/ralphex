# Arc VCS Support

ralphex can run inside Yandex Arc monorepo mounts using a translation script that maps git commands to arc equivalents.

## Setup

### 1. Install the translation script

Copy the script to a location on your PATH:

    cp scripts/arc2git/arc2git.sh ~/.local/bin/arc2git.sh
    chmod +x ~/.local/bin/arc2git.sh

Or reference it directly from the ralphex source tree.

### 2. Configure ralphex

Add to your config file (~/.config/ralphex/config or .ralphex/config):

    vcs_command = ~/.local/bin/arc2git.sh
    default_branch = trunk

default_branch = trunk is required because arc's default branch is trunk, not main or master.

### 3. Verify setup

    cd /path/to/arc/mount
    ralphex --plan "test arc setup"

## How It Works

The arc2git.sh script receives git subcommands from ralphex and translates them to arc equivalents:

- git rev-parse --show-toplevel → arc root
- git checkout -b feature → arc checkout -b feature
- git status --porcelain → arc status --short
- git diff --numstat base...HEAD → parses arc diff base HEAD output
- git check-ignore -q -- path → pattern-matches against .arcignore

Most commands pass through directly since arc is intentionally git-compatible.

## Ignore Files

ralphex uses .arcignore (instead of .gitignore) when the VCS command contains "arc". The .ralphex/progress/ directory is automatically added to .arcignore.

## Prompts

Default prompts use the {{VCS}} template variable, which resolves to "arc" when using arc2git.sh. Claude Code sessions receive arc commands instead of git commands.

## Known Limitations

- No worktree support. The --worktree flag is not available with arc. For parallel work, use arc's multiple mount feature manually. Mount-based parallelism is planned for a future release.
- No arc pr create integration. PR creation must be done manually or via custom finalize prompt.
- arc diff --numstat not supported. The script parses raw diff output instead, which may be slower for large diffs.
- .arcignore pattern matching. The check-ignore translation uses regex matching against .arcignore. Complex glob patterns may not match identically to arc's native ignore behavior.
- Stalemate detection degraded. The `ls-files` and `hash-object` subcommands are not translated. The `--review-patience` stalemate detection feature relies on these for diff fingerprinting; when unavailable, it falls back gracefully (logs a warning, skips fingerprint comparison) but cannot detect unchanged rounds.

## Troubleshooting

### "rev-parse: unsupported arguments"

The script only handles the specific rev-parse subcommands ralphex uses. If you see this error, an unsupported variant was called.

### Branch detection fails

Set default_branch = trunk in config. Arc has no origin/HEAD reference, so auto-detection may not work correctly.

### "worktree not supported"

Remove use_worktree = true from config or don't use --worktree flag. Use arc mount with shared object-store for parallel work instead.
