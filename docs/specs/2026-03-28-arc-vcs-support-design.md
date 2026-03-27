# Yandex Arc VCS Support — Design Spec

## Goal

Enable ralphex to run inside Yandex Arc monorepo mounts, orchestrating Claude Code sessions that use `arc` commands instead of `git`. This is the MVP — basic VCS operations and correct ignore file handling. Mount-based parallelism and `arc pr` integration are post-MVP.

## Context

Arc is Yandex's monorepo VCS. Its CLI is intentionally git-compatible — most commands share identical syntax (`arc add`, `arc commit -m`, `arc checkout -b`, `arc diff`, `arc log`, `arc status`). Key differences from git:

- Default branch is `trunk` (not `main`/`master`)
- No `origin` remote concept — `arc push` with no remote arg
- No `git rev-parse --show-toplevel` — use `arc root` instead
- No `--numstat` flag on `arc diff` — must parse raw diff or `--stat` output
- No `check-ignore` command — must parse `.arcignore` file directly
- No `merge` command — use `rebase` or `up`
- Ignore file is `.arcignore` (not `.gitignore`)
- No git worktrees — Arc uses multiple mounts with shared object-store (post-MVP)
- Working environment is FUSE-based `arc mount`

ralphex already supports custom VCS via `vcs_command` config and has a precedent translation script (`scripts/hg2git/hg2git.sh` for Mercurial). Arc support follows the same pattern but is simpler — most commands pass through with minimal translation.

## Approach

Translation script (`arc2git.sh`) + small Go patches for ignore file and prompt variables. Same pattern as Mercurial support.

## Changes

### 1. Translation Script: `scripts/arc2git/arc2git.sh`

Bash script that receives git subcommands and dispatches to arc equivalents. Configured via `vcs_command = /path/to/arc2git.sh`.

**Command mapping:**

| Git subcommand | Arc translation | Notes |
|---|---|---|
| `rev-parse --show-toplevel` | `arc root` | Different command |
| `rev-parse HEAD` | `arc rev-parse HEAD` | Pass through |
| `rev-parse --verify --quiet <ref>` | `arc rev-parse --quiet <ref>` | Pass through |
| `symbolic-ref --short HEAD` | `arc info --json` → extract branch field | Arc has no `symbolic-ref`; `arc info --json` gives current branch |
| `symbolic-ref refs/remotes/origin/HEAD` | exit 1 | No remote concept; default branch set via config `default_branch = trunk` |
| `show-ref --verify --quiet refs/heads/<name>` | `arc branch --list` + grep for name | Check branch existence |
| `status --porcelain` | `arc status --short` | Verify format matches git porcelain; add conversion if needed |
| `checkout -b <name>` | `arc checkout -b <name>` | Identical |
| `checkout <name>` | `arc checkout <name>` | Identical |
| `add -A` | `arc add -A` | Identical |
| `add <path>` | `arc add <path>` | Identical |
| `mv <src> <dst>` | `arc mv <src> <dst>` | Identical |
| `commit -m "msg"` [+ files] | `arc commit -m "msg"` [+ files] | Identical; no phase-based logic needed (unlike hg) |
| `diff --numstat <base>...HEAD` | Parse `arc diff <base> HEAD` raw output | Arc lacks `--numstat`; count +/- lines per file from unified diff (same technique as hg2git.sh) |
| `diff` (other args) | `arc diff` + pass through args | Identical for `--cached`, `--stat`, plain diff |
| `check-ignore -q -- <path>` | Check `.arcignore` patterns | No arc equivalent; pattern-match against `.arcignore` (same technique as hg2git.sh `.hgignore` check) |
| `log <base>..HEAD --oneline` | `arc log <base>..HEAD --oneline` | Identical syntax |
| `worktree *` | exit 1 with error message | Not supported in MVP; mount-based parallelism is post-MVP |

**Structure:** Case statement on `$subcmd`, same as hg2git.sh. Estimated ~200 lines (simpler than hg2git.sh's 364 due to fewer translations needed).

**Tests:** `scripts/arc2git/arc2git_test.sh` — unit tests for command parsing and dispatch (same pattern as `scripts/hg2git/hg2git_test.sh`).

### 2. Go Change: Configurable Ignore File

**Problem:** `EnsureIgnored()` and `CommitIgnoreChanges()` in `pkg/git/service.go` hardcode `".gitignore"`. This is pure Go file I/O — the translation script never intercepts it. In an arc mount, this creates a useless `.gitignore` instead of updating `.arcignore`.

**Solution:** Add `ignoreFile() string` method to the `backend` interface.

**`pkg/git/external.go`** — `externalBackend.ignoreFile()` implementation:
- Command path contains "arc" → `.arcignore`
- Command path contains "hg" → `.hgignore`
- Default → `.gitignore`

Detection uses `filepath.Base()` of the command string and substring matching. This avoids a new config option — the VCS type is inferred from the existing `vcs_command`.

**`pkg/git/service.go`** — Replace hardcoded `".gitignore"`:
- `EnsureIgnored()` line 490: `filepath.Join(s.repo.root(), s.repo.ignoreFile())`
- `CommitIgnoreChanges()` line 546+: `s.repo.ignoreFile()` for `fileHasChanges()`, `add()`, and `commitFiles()`
- Log messages: use dynamic filename

~15 lines of production code change.

### 3. Go Change: `{{VCS}}` Template Variable

**Problem:** Default prompts contain literal `git` commands (e.g., `git diff {{DEFAULT_BRANCH}}...HEAD`). Claude Code executes these in the working directory. Inside an arc mount, these fail.

**Solution:** Add `{{VCS}}` template variable to `replacePromptVariables()` in `pkg/processor/prompts.go`.

Detection logic (same as ignore file):
- `vcs_command` contains "arc" → `{{VCS}}` = `arc`
- `vcs_command` contains "hg" → `{{VCS}}` = `hg`
- Default → `{{VCS}}` = `git`

### 4. Prompt Changes: VCS-Agnostic Defaults

Update all prompt files in `pkg/config/defaults/prompts/` to use `{{VCS}}` instead of hardcoded `git`:

**`review_first.txt` and `review_second.txt`:**
- `git log` → `{{VCS}} log`
- `git diff` → `{{VCS}} diff`
- `git commit` → `{{VCS}} commit`

**`finalize.txt`:**
- `git fetch origin` → `{{VCS}} pull {{DEFAULT_BRANCH}}` (no `origin` in arc; `pull` works for both git and arc)
- `git rebase origin/{{DEFAULT_BRANCH}}` → `{{VCS}} rebase {{DEFAULT_BRANCH}}` (for git, `{{DEFAULT_BRANCH}}` already resolves to `origin/main` when appropriate via `GetDefaultBranch()`)
- `git log origin/{{DEFAULT_BRANCH}}..HEAD` → `{{VCS}} log {{DEFAULT_BRANCH}}..HEAD`

**`codex_review.txt` and `custom_review.txt`:**
- `{{DIFF_INSTRUCTION}}` already uses template variables; update `getDiffInstruction()` in `pkg/processor/prompts.go` to use `{{VCS}}` instead of hardcoded `git`

### 5. Documentation: `docs/arc-support.md`

Setup guide covering:
- Required config (`vcs_command`, `default_branch = trunk`)
- Script installation
- Known limitations (no worktree, no `arc pr` integration yet)
- Troubleshooting (common arc-specific issues)

## What Does NOT Change

- `pkg/git/` package name and types — it's the VCS abstraction layer, not git-specific despite the name
- Backend interface methods (except adding `ignoreFile()`)
- Config file format and merge strategy
- CLI flags
- Worktree mode behavior — `arc2git.sh` returns error for worktree commands (same as hg2git.sh)
- Agent files — no VCS-specific content

## Config Example

```ini
# ~/.config/ralphex/config
vcs_command = ~/scripts/arc2git.sh
default_branch = trunk
```

Or per-project:

```ini
# .ralphex/config
vcs_command = ~/scripts/arc2git.sh
default_branch = trunk
```

## Post-MVP (Future Work)

1. **Arc mount-based parallelism** — replace `--worktree` with `arc mount --object-store` for isolated parallel work. Uses the pattern from `arc-mount.md` skill: create mount at `{MAIN_MOUNT}_{branch}`, shared object-store, cleanup via `arc unmount --forget`.

2. **`arc pr create` in finalize** — add `arc pr create --push -m "..."` to finalize step when VCS is arc. May need a `{{PR_CREATE}}` template variable or arc-specific finalize prompt.

3. **Full arc integration** — native Go backend if the translation script proves insufficient for advanced workflows.

## Testing Strategy

- **Script tests:** `arc2git_test.sh` — mock `arc` binary, verify each subcommand translation
- **Go unit tests:** ignore file detection from command name, `{{VCS}}` variable resolution
- **Integration:** verify default `git` behavior unchanged (backward compatibility)
- **Manual e2e:** run ralphex with `arc2git.sh` inside an arc mount, verify full task+review cycle

## Success Criteria

- ralphex executes plans inside arc mount: branch creation, task loop, review phases all work
- `.arcignore` used instead of `.gitignore` for progress file entries
- Claude Code sessions receive `arc` commands in prompts (not `git`)
- Default `git` behavior completely unchanged (zero regression)
- `--worktree` flag returns clear error when `vcs_command` is arc-based
