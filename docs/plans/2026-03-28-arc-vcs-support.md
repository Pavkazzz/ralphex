# Yandex Arc VCS Support Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Enable ralphex to run inside Yandex Arc monorepo mounts via a translation script and small Go patches for ignore file and prompt variables.

**Architecture:** Translation script (`scripts/arc2git/arc2git.sh`) maps git subcommands to arc equivalents, following the hg2git.sh pattern. Go code gains `ignoreFile()` on the backend interface (auto-detected from command name) and `{{VCS}}` template variable in prompts. All default prompts switch from hardcoded `git` to `{{VCS}}`.

**Tech Stack:** Bash (translation script), Go (backend + prompts), INI config

**Spec:** `docs/specs/2026-03-28-arc-vcs-support-design.md`

---

### Task 1: Add `ignoreFile()` to backend interface and externalBackend

**Files:**
- Modify: `pkg/git/service.go:24-47` (backend interface)
- Modify: `pkg/git/external.go` (add method to externalBackend)
- Modify: `pkg/git/external_test.go` (add tests)

- [x] **Step 1: Write the failing test for ignoreFile detection**

Add to `pkg/git/external_test.go`:

```go
func TestExternalBackend_ignoreFile(t *testing.T) {
	tests := []struct {
		name    string
		command string
		want    string
	}{
		{"default git", "git", ".gitignore"},
		{"arc2git script", "/path/to/arc2git.sh", ".arcignore"},
		{"arc command", "arc", ".arcignore"},
		{"hg2git script", "/home/user/scripts/hg2git.sh", ".hgignore"},
		{"hg command", "hg", ".hgignore"},
		{"custom with arc in path", "/opt/tools/arc2git", ".arcignore"},
		{"unrelated command", "custom-vcs", ".gitignore"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			eb := &externalBackend{command: tt.command}
			assert.Equal(t, tt.want, eb.ignoreFile())
		})
	}
}
```

- [x] **Step 2: Run test to verify it fails**

Run: `cd /home/p-mosein/ExtraSource/ralphex && go test ./pkg/git/ -run TestExternalBackend_ignoreFile -v`
Expected: compilation error — `ignoreFile` not defined

- [x] **Step 3: Add `ignoreFile()` to backend interface**

In `pkg/git/service.go`, add to the `backend` interface after `pruneWorktrees() error` (line 46):

```go
	ignoreFile() string // returns VCS-specific ignore filename (.gitignore, .arcignore, .hgignore)
```

- [x] **Step 4: Implement `ignoreFile()` on externalBackend**

Add to `pkg/git/external.go` after the `pruneWorktrees` method:

```go
// ignoreFile returns the VCS-specific ignore filename based on the configured command.
// arc-based commands use .arcignore, hg-based use .hgignore, default is .gitignore.
func (e *externalBackend) ignoreFile() string {
	base := strings.ToLower(filepath.Base(e.command))
	switch {
	case strings.Contains(base, "arc"):
		return ".arcignore"
	case strings.Contains(base, "hg"):
		return ".hgignore"
	default:
		return ".gitignore"
	}
}
```

- [x] **Step 5: Run test to verify it passes**

Run: `cd /home/p-mosein/ExtraSource/ralphex && go test ./pkg/git/ -run TestExternalBackend_ignoreFile -v`
Expected: PASS

- [x] **Step 6: Verify all existing tests still pass**

Run: `cd /home/p-mosein/ExtraSource/ralphex && go test ./pkg/git/ -v`
Expected: all PASS

- [x] **Step 7: Commit**

```bash
git add pkg/git/service.go pkg/git/external.go pkg/git/external_test.go
git commit -m "feat: add ignoreFile() to backend interface for VCS-specific ignore files"
```

---

### Task 2: Use `ignoreFile()` in service.go instead of hardcoded `.gitignore`

**Files:**
- Modify: `pkg/git/service.go:478-560` (EnsureIgnored + CommitIgnoreChanges)
- Modify: `pkg/git/service_test.go` (add arc-specific tests)

- [x] **Step 1: Write the failing tests for arc ignore file**

Add to `pkg/git/service_test.go` inside `TestService_EnsureIgnored`:

```go
	t.Run("uses .arcignore for arc-based vcs command", func(t *testing.T) {
		dir := setupTestRepo(t)
		svc := newTestService(t, dir)
		// override the backend command to simulate arc
		svc.repo.(*externalBackend).command = "arc2git.sh"

		err := svc.EnsureIgnored(".ralphex/progress/", ".ralphex/progress/progress-test.txt")
		require.NoError(t, err)

		arcignorePath := filepath.Join(dir, ".arcignore")
		content, err := os.ReadFile(arcignorePath)
		require.NoError(t, err)
		assert.Contains(t, string(content), ".ralphex/progress/")
		assert.Contains(t, string(content), "# ralphex")

		// verify .gitignore was NOT created
		gitignorePath := filepath.Join(dir, ".gitignore")
		_, err = os.ReadFile(gitignorePath)
		assert.True(t, os.IsNotExist(err), "should not create .gitignore for arc backend")
	})
```

Add to `TestService_CommitIgnoreChanges`:

```go
	t.Run("commits .arcignore for arc-based vcs command", func(t *testing.T) {
		dir := setupTestRepo(t)
		svc := newTestService(t, dir)
		svc.repo.(*externalBackend).command = "arc2git.sh"

		err := svc.EnsureIgnored(".ralphex/progress/", ".ralphex/progress/progress-test.txt")
		require.NoError(t, err)

		changed, err := svc.repo.fileHasChanges(".arcignore")
		require.NoError(t, err)
		assert.True(t, changed, ".arcignore should be dirty")

		err = svc.CommitIgnoreChanges()
		require.NoError(t, err)

		changed, err = svc.repo.fileHasChanges(".arcignore")
		require.NoError(t, err)
		assert.False(t, changed, ".arcignore should be clean after commit")
	})
```

- [x] **Step 2: Run tests to verify they fail**

Run: `cd /home/p-mosein/ExtraSource/ralphex && go test ./pkg/git/ -run "arcignore|arc-based" -v`
Expected: FAIL — `.arcignore` not found (code still writes `.gitignore`)

- [x] **Step 3: Update `EnsureIgnored()` to use `ignoreFile()`**

In `pkg/git/service.go`, replace the `EnsureIgnored` method body. Change line 490 and all subsequent hardcoded `.gitignore` references:

```go
func (s *Service) EnsureIgnored(pattern, probePath string) error {
	// check if already ignored - if check fails, proceed to add pattern anyway
	ignored, err := s.repo.isIgnored(probePath)
	if err == nil && ignored {
		return nil // already ignored
	}
	if err != nil {
		s.log.Printf("warning: checking ignore status: %v, adding pattern anyway\n", err)
	}

	ignoreFileName := s.repo.ignoreFile()

	// check if ralphex comment already exists in ignore file (matches both current "# ralphex"
	// and legacy "# ralphex progress logs" from older versions for backward compatibility)
	ignorePath := filepath.Join(s.repo.root(), ignoreFileName)
	hasComment := false
	endsWithNewline := true // assume true for new files (O_CREATE)
	if existing, readErr := os.ReadFile(ignorePath); readErr == nil { //nolint:gosec // ignore file is world-readable
		for line := range strings.SplitSeq(string(existing), "\n") {
			trimmed := strings.TrimSpace(line)
			if trimmed == "# ralphex" || trimmed == "# ralphex progress logs" {
				hasComment = true
				break
			}
		}
		endsWithNewline = len(existing) == 0 || existing[len(existing)-1] == '\n'
	}

	// write to ignore file at repo root
	f, err := os.OpenFile(ignorePath, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644) //nolint:gosec // ignore file needs world-readable
	if err != nil {
		return fmt.Errorf("open %s: %w", ignoreFileName, err)
	}

	var writeErr error
	if hasComment {
		if endsWithNewline {
			_, writeErr = fmt.Fprintf(f, "%s\n", pattern)
		} else {
			_, writeErr = fmt.Fprintf(f, "\n%s\n", pattern)
		}
	} else {
		_, writeErr = fmt.Fprintf(f, "\n# ralphex\n%s\n", pattern)
	}
	if writeErr != nil {
		_ = f.Close() // close on write error, ignore close error since write already failed
		return fmt.Errorf("write %s: %w", ignoreFileName, writeErr)
	}

	if err := f.Close(); err != nil {
		return fmt.Errorf("close %s: %w", ignoreFileName, err)
	}

	s.log.Printf("added %s to %s\n", pattern, ignoreFileName)
	return nil
}
```

- [x] **Step 4: Update `CommitIgnoreChanges()` to use `ignoreFile()`**

Replace the `CommitIgnoreChanges` method body:

```go
func (s *Service) CommitIgnoreChanges() error {
	ignoreFileName := s.repo.ignoreFile()
	changed, err := s.repo.fileHasChanges(ignoreFileName)
	if err != nil {
		return fmt.Errorf("check %s status: %w", ignoreFileName, err)
	}
	if !changed {
		return nil
	}
	if err := s.repo.add(ignoreFileName); err != nil {
		return fmt.Errorf("stage %s: %w", ignoreFileName, err)
	}
	if err := s.repo.commitFiles(s.appendTrailer(fmt.Sprintf("add ralphex entries to %s", ignoreFileName)), ignoreFileName); err != nil {
		return fmt.Errorf("commit %s: %w", ignoreFileName, err)
	}
	s.log.Printf("committed %s changes\n", ignoreFileName)
	return nil
}
```

- [x] **Step 5: Run the new arc tests**

Run: `cd /home/p-mosein/ExtraSource/ralphex && go test ./pkg/git/ -run "arcignore|arc-based" -v`
Expected: PASS

- [x] **Step 6: Run all git package tests**

Run: `cd /home/p-mosein/ExtraSource/ralphex && go test ./pkg/git/ -v`
Expected: all PASS (existing `.gitignore` tests still pass because default command is "git")

- [x] **Step 7: Commit**

```bash
git add pkg/git/service.go pkg/git/service_test.go
git commit -m "feat: use ignoreFile() for VCS-specific ignore file in EnsureIgnored and CommitIgnoreChanges"
```

---

### Task 3: Add `{{VCS}}` template variable and update `getDiffInstruction`

**Files:**
- Modify: `pkg/processor/prompts.go:67-102` (replaceBaseVariables, getDiffInstruction, appendCommitTrailerInstruction)
- Modify: `pkg/processor/prompts_test.go` (add tests)

- [x] **Step 1: Write failing tests**

Add to `pkg/processor/prompts_test.go`:

```go
func TestRunner_getVcsCommand(t *testing.T) {
	tests := []struct {
		name       string
		vcsCommand string
		want       string
	}{
		{"default empty", "", "git"},
		{"explicit git", "git", "git"},
		{"arc2git script", "/path/to/arc2git.sh", "arc"},
		{"arc command", "arc", "arc"},
		{"hg2git script", "/home/user/scripts/hg2git.sh", "hg"},
		{"hg command", "hg", "hg"},
		{"unrelated", "custom-vcs", "git"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			r := &Runner{cfg: Config{AppConfig: &config.Config{VcsCommand: tt.vcsCommand}}}
			assert.Equal(t, tt.want, r.getVcsCommand())
		})
	}
}

func TestRunner_replaceBaseVariables_VCS(t *testing.T) {
	t.Run("replaces VCS with arc for arc2git command", func(t *testing.T) {
		r := &Runner{cfg: Config{
			DefaultBranch: "trunk",
			AppConfig:     &config.Config{VcsCommand: "/path/to/arc2git.sh"},
		}}
		result := r.replaceBaseVariables("run {{VCS}} diff {{DEFAULT_BRANCH}}...HEAD")
		assert.Equal(t, "run arc diff trunk...HEAD", result)
	})

	t.Run("replaces VCS with git by default", func(t *testing.T) {
		r := &Runner{cfg: Config{
			DefaultBranch: "main",
			AppConfig:     &config.Config{},
		}}
		result := r.replaceBaseVariables("run {{VCS}} diff {{DEFAULT_BRANCH}}...HEAD")
		assert.Equal(t, "run git diff main...HEAD", result)
	})

	t.Run("nil AppConfig defaults to git", func(t *testing.T) {
		r := &Runner{cfg: Config{DefaultBranch: "main"}}
		result := r.replaceBaseVariables("{{VCS}} status")
		assert.Equal(t, "git status", result)
	})
}

func TestRunner_getDiffInstruction_vcsAware(t *testing.T) {
	t.Run("uses arc for arc backend", func(t *testing.T) {
		r := &Runner{cfg: Config{
			DefaultBranch: "trunk",
			AppConfig:     &config.Config{VcsCommand: "arc2git.sh"},
		}}
		result := r.getDiffInstruction(true)
		assert.Equal(t, "arc diff trunk...HEAD", result)
	})

	t.Run("uses arc for subsequent iteration", func(t *testing.T) {
		r := &Runner{cfg: Config{
			AppConfig: &config.Config{VcsCommand: "arc2git.sh"},
		}}
		result := r.getDiffInstruction(false)
		assert.Equal(t, "arc diff", result)
	})
}

func TestRunner_appendCommitTrailerInstruction_vcsAware(t *testing.T) {
	t.Run("uses arc in trailer instruction", func(t *testing.T) {
		r := &Runner{cfg: Config{
			AppConfig: &config.Config{
				VcsCommand:    "arc2git.sh",
				CommitTrailer: "Co-authored-by: ralphex",
			},
		}}
		result := r.appendCommitTrailerInstruction("prompt")
		assert.Contains(t, result, "When making arc commits")
		assert.NotContains(t, result, "git commits")
	})
}
```

- [x] **Step 2: Run tests to verify they fail**

Run: `cd /home/p-mosein/ExtraSource/ralphex && go test ./pkg/processor/ -run "getVcsCommand|_VCS|vcsAware" -v`
Expected: compilation error — `getVcsCommand` not defined

- [x] **Step 3: Implement `getVcsCommand()` helper**

Add to `pkg/processor/prompts.go` after `getPlansDir()` (after line 210):

```go
// getVcsCommand returns the short VCS command name for use in prompts.
// detected from AppConfig.VcsCommand: arc-based → "arc", hg-based → "hg", default → "git".
func (r *Runner) getVcsCommand() string {
	if r.cfg.AppConfig == nil || r.cfg.AppConfig.VcsCommand == "" {
		return "git"
	}
	base := strings.ToLower(filepath.Base(r.cfg.AppConfig.VcsCommand))
	switch {
	case strings.Contains(base, "arc"):
		return "arc"
	case strings.Contains(base, "hg"):
		return "hg"
	default:
		return "git"
	}
}
```

Add `"path/filepath"` to imports if not already present.

- [x] **Step 4: Add `{{VCS}}` to `replaceBaseVariables()`**

In `pkg/processor/prompts.go`, add after the `{{PLANS_DIR}}` replacement (line 79):

```go
	result = strings.ReplaceAll(result, "{{VCS}}", r.getVcsCommand())
```

Update the comment on line 68 to include `{{VCS}}`:
```go
// supported: {{PLAN_FILE}}, {{PROGRESS_FILE}}, {{GOAL}}, {{DEFAULT_BRANCH}}, {{PLANS_DIR}}, {{VCS}}
```

- [x] **Step 5: Update `getDiffInstruction()` to use VCS command**

Replace `getDiffInstruction()` (lines 97-102):

```go
func (r *Runner) getDiffInstruction(isFirstIteration bool) string {
	vcs := r.getVcsCommand()
	if isFirstIteration {
		return fmt.Sprintf("%s diff %s...HEAD", vcs, r.getDefaultBranch())
	}
	return vcs + " diff"
}
```

- [x] **Step 6: Update `appendCommitTrailerInstruction()` to use VCS command**

Replace the hardcoded "git" in `appendCommitTrailerInstruction()` (line 89):

```go
	return prompt + "\n\nWhen making " + r.getVcsCommand() + " commits, add the following trailer" +
		" after a blank line at the end of the commit message:\n" +
		r.cfg.AppConfig.CommitTrailer
```

- [x] **Step 7: Run the new tests**

Run: `cd /home/p-mosein/ExtraSource/ralphex && go test ./pkg/processor/ -run "getVcsCommand|_VCS|vcsAware" -v`
Expected: PASS

- [x] **Step 8: Run all processor tests**

Run: `cd /home/p-mosein/ExtraSource/ralphex && go test ./pkg/processor/ -v`
Expected: all PASS (existing tests use default git config, so `{{VCS}}` → `git`)

- [x] **Step 9: Commit**

```bash
git add pkg/processor/prompts.go pkg/processor/prompts_test.go
git commit -m "feat: add {{VCS}} template variable and VCS-aware diff instruction"
```

---

### Task 4: Update default prompt files to use `{{VCS}}`

**Files:**
- Modify: `pkg/config/defaults/prompts/review_first.txt`
- Modify: `pkg/config/defaults/prompts/review_second.txt`
- Modify: `pkg/config/defaults/prompts/finalize.txt`

- [x] **Step 1: Update review_first.txt**

Replace all hardcoded `git` command references with `{{VCS}}`:

Line 5 (available variables comment): add `#   {{VCS}} - VCS command name (git, arc, hg)`
Line 21: `` `git log `` → `` `{{VCS}} log ``
Line 22: `` `git diff `` → `` `{{VCS}} diff ``
Line 39: `` `git diff {{DEFAULT_BRANCH}}...HEAD` and `git diff --stat `` → `` `{{VCS}} diff {{DEFAULT_BRANCH}}...HEAD` and `{{VCS}} diff --stat ``
Line 69: `` `git commit `` → `` `{{VCS}} commit ``

- [x] **Step 2: Update review_second.txt**

Same replacements:

Line 5 (available variables comment): add `#   {{VCS}} - VCS command name (git, arc, hg)`
Line 21: `` `git log `` → `` `{{VCS}} log ``
Line 22: `` `git diff `` → `` `{{VCS}} diff ``
Line 36: `` `git diff {{DEFAULT_BRANCH}}...HEAD` and `git diff --stat `` → `` `{{VCS}} diff {{DEFAULT_BRANCH}}...HEAD` and `{{VCS}} diff --stat ``
Line 68: `` `git commit `` → `` `{{VCS}} commit ``

- [x] **Step 3: Update finalize.txt**

Replace git commands and remove `origin` references:

Line 5 (available variables comment): add `#   {{VCS}} - VCS command name (git, arc, hg)`
Line 14: `` `git fetch origin` `` → `` `{{VCS}} pull {{DEFAULT_BRANCH}}` ``
Line 17: `` `git rebase origin/{{DEFAULT_BRANCH}}` `` → `` `{{VCS}} rebase {{DEFAULT_BRANCH}}` ``
Line 19: `` `git rebase --abort` `` → `` `{{VCS}} rebase --abort` ``
Line 22: `` `git log origin/{{DEFAULT_BRANCH}}..HEAD --oneline` `` → `` `{{VCS}} log {{DEFAULT_BRANCH}}..HEAD --oneline` ``
Line 28: `` `git rebase -i origin/{{DEFAULT_BRANCH}}` `` → `` `{{VCS}} rebase -i {{DEFAULT_BRANCH}}` ``

- [x] **Step 4: Verify prompts render correctly for git (backward compat)**

Run: `cd /home/p-mosein/ExtraSource/ralphex && go test ./pkg/processor/ -run "replacePromptVariables|replaceBaseVariables" -v`
Expected: all PASS — existing tests use default git config, so `{{VCS}}` → `git`

- [x] **Step 5: Run full test suite**

Run: `cd /home/p-mosein/ExtraSource/ralphex && make test`
Expected: all PASS

- [x] **Step 6: Commit**

```bash
git add pkg/config/defaults/prompts/review_first.txt pkg/config/defaults/prompts/review_second.txt pkg/config/defaults/prompts/finalize.txt
git commit -m "feat: replace hardcoded git with {{VCS}} in default prompt files"
```

---

### Task 5: Create `arc2git.sh` translation script

**Files:**
- Create: `scripts/arc2git/arc2git.sh`

- [x] **Step 1: Create the translation script**

Create `scripts/arc2git/arc2git.sh`:

```bash
#!/usr/bin/env bash
# arc2git.sh — translates git subcommands to Yandex Arc equivalents.
#
# usage: configure ralphex with vcs_command = /path/to/arc2git.sh
# the script receives the same arguments as git and dispatches on the
# first argument (subcommand) via a case statement.
#
# arc is intentionally git-compatible for most commands. key differences:
#   - rev-parse --show-toplevel → arc root
#   - no --numstat on arc diff → parse raw diff output
#   - no check-ignore → pattern-match against .arcignore
#   - no origin remote concept → arc push with no remote
#   - default branch is trunk (configured via default_branch = trunk)

set -euo pipefail

subcmd="${1:-}"
shift || true

case "$subcmd" in

# ---------------------------------------------------------------------------
# repository info commands
# ---------------------------------------------------------------------------

rev-parse)
    if [[ "${1:-}" == "--show-toplevel" ]]; then
        arc root
    elif [[ "${1:-}" == "HEAD" ]]; then
        arc rev-parse HEAD
    elif [[ "${1:-}" == "--verify" && "${2:-}" == "--quiet" ]]; then
        ref="${3:-}"
        if arc rev-parse --quiet "$ref" >/dev/null 2>&1; then
            exit 0
        else
            exit 1
        fi
    else
        # fallback: try to resolve arbitrary ref
        ref="${*}"
        if [[ -n "$ref" ]]; then
            arc rev-parse "$ref" 2>/dev/null || exit 1
        else
            echo "arc2git: rev-parse: unsupported arguments" >&2
            exit 1
        fi
    fi
    ;;

symbolic-ref)
    if [[ "${1:-}" == "--short" && "${2:-}" == "HEAD" ]]; then
        # arc info --json returns current branch; parse with lightweight tools
        branch=$(arc info --json 2>/dev/null | grep -o '"branch":"[^"]*"' | head -1 | cut -d'"' -f4)
        if [[ -n "$branch" ]]; then
            echo "$branch"
        else
            echo "arc2git: symbolic-ref: cannot determine current branch" >&2
            exit 128
        fi
    elif [[ "${1:-}" == "refs/remotes/origin/HEAD" ]]; then
        # no remote refs concept in arc
        exit 1
    else
        echo "arc2git: symbolic-ref: unsupported arguments: $*" >&2
        exit 128
    fi
    ;;

show-ref)
    if [[ "${1:-}" == "--verify" && "${2:-}" == "--quiet" ]]; then
        ref="${3:-}"
        # extract branch name from refs/heads/<name>
        name="${ref#refs/heads/}"
        if arc branch --list 2>/dev/null | grep -q "^[* ] *${name}$"; then
            exit 0
        else
            exit 1
        fi
    else
        echo "arc2git: show-ref: unsupported arguments: $*" >&2
        exit 1
    fi
    ;;

# ---------------------------------------------------------------------------
# status command
# ---------------------------------------------------------------------------

status)
    porcelain=false
    paths=()
    dashdash=false

    for arg in "$@"; do
        if [[ "$dashdash" == true ]]; then
            paths+=("$arg")
        elif [[ "$arg" == "--" ]]; then
            dashdash=true
        elif [[ "$arg" == "--porcelain" ]]; then
            porcelain=true
        elif [[ "$arg" == "-uall" ]]; then
            : # no-op
        fi
    done

    if [[ "$porcelain" == true ]]; then
        # arc status --short produces git-like short format
        arc status --short "${paths[@]+"${paths[@]}"}" 2>/dev/null || true
    else
        arc status "${paths[@]+"${paths[@]}"}"
    fi
    ;;

# ---------------------------------------------------------------------------
# branch commands
# ---------------------------------------------------------------------------

checkout)
    if [[ "${1:-}" == "-b" ]]; then
        shift
        arc checkout -b "$@"
    else
        arc checkout "$@"
    fi
    ;;

# ---------------------------------------------------------------------------
# staging and file operations
# ---------------------------------------------------------------------------

add)
    arc add "$@"
    ;;

mv)
    arc mv "$@"
    ;;

# ---------------------------------------------------------------------------
# commit command
# ---------------------------------------------------------------------------

commit)
    arc commit "$@"
    ;;

# ---------------------------------------------------------------------------
# diff command
# ---------------------------------------------------------------------------

diff)
    # parse --numstat <base>...HEAD (ralphex calls this for DiffStats)
    numstat=false
    base=""

    for arg in "$@"; do
        if [[ "$arg" == "--numstat" ]]; then
            numstat=true
        elif [[ "$arg" == *"...HEAD" ]]; then
            base="${arg%...HEAD}"
        elif [[ "$arg" == *"..."* ]]; then
            base="${arg%%...*}"
        fi
    done

    if [[ "$numstat" == true && -n "$base" ]]; then
        # produce per-file numstat format: added\tremoved\tfile
        diff_output=$(arc diff "$base" HEAD 2>/dev/null) || true
        if [[ -z "$diff_output" ]]; then
            exit 0
        fi

        declare -A added
        declare -A removed
        current_file=""

        while IFS= read -r line; do
            if [[ "$line" =~ ^\+\+\+\ b/(.+)$ ]]; then
                current_file="${BASH_REMATCH[1]}"
            elif [[ "$line" =~ ^---\ a/(.+)$ ]]; then
                # use --- a/ as fallback for deleted files (+++ /dev/null)
                current_file="${BASH_REMATCH[1]}"
            elif [[ -n "$current_file" ]]; then
                if [[ "$line" =~ ^\+[^+] ]] || [[ "$line" =~ ^\+$ ]]; then
                    added[$current_file]=$(( ${added[$current_file]:-0} + 1 ))
                elif [[ "$line" =~ ^-[^-] ]] || [[ "$line" =~ ^-$ ]]; then
                    removed[$current_file]=$(( ${removed[$current_file]:-0} + 1 ))
                fi
            fi
        done <<< "$diff_output"

        # collect all unique files
        declare -A all_files
        for f in "${!added[@]}"; do all_files[$f]=1; done
        for f in "${!removed[@]}"; do all_files[$f]=1; done

        for f in "${!all_files[@]}"; do
            printf '%s\t%s\t%s\n' "${added[$f]:-0}" "${removed[$f]:-0}" "$f"
        done
    else
        # plain diff, pass through all original args
        arc diff "$@"
    fi
    ;;

# ---------------------------------------------------------------------------
# ignore check
# ---------------------------------------------------------------------------

check-ignore)
    # parse: check-ignore -q -- <path>
    path=""
    for arg in "$@"; do
        if [[ "$arg" == "-q" || "$arg" == "--" ]]; then
            continue
        fi
        path="$arg"
    done

    if [[ -z "$path" ]]; then
        exit 1
    fi

    # check against .arcignore patterns
    if [[ -f .arcignore ]]; then
        while IFS= read -r pattern; do
            # skip empty lines and comments
            [[ -z "$pattern" || "$pattern" =~ ^# ]] && continue
            if echo "$path" | grep -qE "$pattern" 2>/dev/null; then
                exit 0  # matches an ignore pattern
            fi
        done < .arcignore
    fi
    exit 1  # not ignored
    ;;

# ---------------------------------------------------------------------------
# log command
# ---------------------------------------------------------------------------

log)
    arc log "$@"
    ;;

# ---------------------------------------------------------------------------
# worktree (not supported — use arc mount for parallel work)
# ---------------------------------------------------------------------------

worktree)
    echo "worktree not supported with arc backend (use arc mount for parallel work)" >&2
    exit 1
    ;;

# ---------------------------------------------------------------------------
# unknown command
# ---------------------------------------------------------------------------

*)
    echo "arc2git: unsupported git command: $subcmd" >&2
    exit 1
    ;;

esac
```

- [x] **Step 2: Make executable**

Run: `chmod +x scripts/arc2git/arc2git.sh`

- [x] **Step 3: Verify script syntax**

Run: `bash -n scripts/arc2git/arc2git.sh && echo "syntax ok"`
Expected: "syntax ok"

- [x] **Step 4: Commit**

```bash
git add scripts/arc2git/arc2git.sh
git commit -m "feat: add arc2git.sh translation script for Yandex Arc support"
```

---

### Task 6: Add tests for `arc2git.sh`

**Files:**
- Create: `scripts/arc2git/arc2git_test.sh`

- [ ] **Step 1: Create test script**

Create `scripts/arc2git/arc2git_test.sh`:

```bash
#!/usr/bin/env bash
# arc2git_test.sh — tests for arc2git.sh translation script
#
# runs arc2git.sh with a mock arc binary that records invocations
# and returns predefined output.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ARC2GIT="$SCRIPT_DIR/arc2git.sh"

passed=0
failed=0
total=0

pass() { passed=$((passed + 1)); total=$((total + 1)); echo "  PASS: $1"; }
fail() { failed=$((failed + 1)); total=$((total + 1)); echo "  FAIL: $1"; }

# create temp dir with mock arc
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

MOCK_ARC="$TMPDIR/arc"
cat > "$MOCK_ARC" << 'MOCK'
#!/usr/bin/env bash
# mock arc — records args and returns predefined responses
echo "$@" >> "$MOCK_LOG"
case "$1" in
    root)
        echo "/mock/repo/root"
        ;;
    rev-parse)
        if [[ "${2:-}" == "HEAD" ]]; then
            echo "abc1234def5678"
        elif [[ "${2:-}" == "--quiet" ]]; then
            exit 0
        fi
        ;;
    info)
        if [[ "${2:-}" == "--json" ]]; then
            echo '{"branch":"my-feature","commit":"abc123"}'
        fi
        ;;
    branch)
        if [[ "${2:-}" == "--list" ]]; then
            echo "  trunk"
            echo "* my-feature"
            echo "  other-branch"
        fi
        ;;
    status)
        if [[ "${2:-}" == "--short" ]]; then
            echo " M file.go"
            echo "?? new.txt"
        fi
        ;;
    checkout|add|mv|commit|diff|log)
        echo "arc $*"
        ;;
    *)
        echo "arc: unknown command $1" >&2
        exit 1
        ;;
esac
MOCK
chmod +x "$MOCK_ARC"

export PATH="$TMPDIR:$PATH"
export MOCK_LOG="$TMPDIR/arc.log"

# ---------------------------------------------------------------------------
echo "=== rev-parse tests ==="

> "$MOCK_LOG"
out=$("$ARC2GIT" rev-parse --show-toplevel 2>&1)
if [[ "$out" == "/mock/repo/root" ]]; then
    pass "rev-parse --show-toplevel calls arc root"
else
    fail "rev-parse --show-toplevel: got '$out'"
fi

> "$MOCK_LOG"
out=$("$ARC2GIT" rev-parse HEAD 2>&1)
if [[ "$out" == "abc1234def5678" ]]; then
    pass "rev-parse HEAD returns hash"
else
    fail "rev-parse HEAD: got '$out'"
fi

> "$MOCK_LOG"
"$ARC2GIT" rev-parse --verify --quiet some-ref >/dev/null 2>&1
rc=$?
if [[ $rc -eq 0 ]]; then
    pass "rev-parse --verify --quiet exits 0 for valid ref"
else
    fail "rev-parse --verify --quiet should exit 0, got $rc"
fi

# ---------------------------------------------------------------------------
echo "=== symbolic-ref tests ==="

> "$MOCK_LOG"
out=$("$ARC2GIT" symbolic-ref --short HEAD 2>&1)
if [[ "$out" == "my-feature" ]]; then
    pass "symbolic-ref --short HEAD returns branch from arc info"
else
    fail "symbolic-ref --short HEAD: got '$out'"
fi

> "$MOCK_LOG"
if "$ARC2GIT" symbolic-ref refs/remotes/origin/HEAD >/dev/null 2>&1; then
    fail "symbolic-ref refs/remotes/origin/HEAD should fail"
else
    pass "symbolic-ref refs/remotes/origin/HEAD exits non-zero (no remote concept)"
fi

# ---------------------------------------------------------------------------
echo "=== show-ref tests ==="

> "$MOCK_LOG"
if "$ARC2GIT" show-ref --verify --quiet refs/heads/my-feature 2>/dev/null; then
    pass "show-ref finds existing branch"
else
    fail "show-ref should find my-feature"
fi

> "$MOCK_LOG"
if "$ARC2GIT" show-ref --verify --quiet refs/heads/nonexistent 2>/dev/null; then
    fail "show-ref should not find nonexistent branch"
else
    pass "show-ref exits non-zero for nonexistent branch"
fi

# ---------------------------------------------------------------------------
echo "=== status tests ==="

> "$MOCK_LOG"
out=$("$ARC2GIT" status --porcelain 2>&1)
if echo "$out" | grep -q " M file.go"; then
    pass "status --porcelain shows modified files"
else
    fail "status --porcelain: got '$out'"
fi

# ---------------------------------------------------------------------------
echo "=== checkout tests ==="

> "$MOCK_LOG"
"$ARC2GIT" checkout -b new-branch >/dev/null 2>&1
if grep -q "checkout -b new-branch" "$MOCK_LOG"; then
    pass "checkout -b passes through to arc"
else
    fail "checkout -b: logged '$(cat "$MOCK_LOG")'"
fi

> "$MOCK_LOG"
"$ARC2GIT" checkout existing-branch >/dev/null 2>&1
if grep -q "checkout existing-branch" "$MOCK_LOG"; then
    pass "checkout passes through to arc"
else
    fail "checkout: logged '$(cat "$MOCK_LOG")'"
fi

# ---------------------------------------------------------------------------
echo "=== add tests ==="

> "$MOCK_LOG"
"$ARC2GIT" add file.go >/dev/null 2>&1
if grep -q "add file.go" "$MOCK_LOG"; then
    pass "add passes through to arc"
else
    fail "add: logged '$(cat "$MOCK_LOG")'"
fi

> "$MOCK_LOG"
"$ARC2GIT" add -A >/dev/null 2>&1
if grep -q "add -A" "$MOCK_LOG"; then
    pass "add -A passes through to arc"
else
    fail "add -A: logged '$(cat "$MOCK_LOG")'"
fi

# ---------------------------------------------------------------------------
echo "=== commit tests ==="

> "$MOCK_LOG"
"$ARC2GIT" commit -m "test message" >/dev/null 2>&1
if grep -q "commit -m test message" "$MOCK_LOG"; then
    pass "commit passes through to arc"
else
    fail "commit: logged '$(cat "$MOCK_LOG")'"
fi

# ---------------------------------------------------------------------------
echo "=== check-ignore tests ==="

# create .arcignore in temp dir for testing
ORIG_DIR="$(pwd)"
cd "$TMPDIR"
echo '\.ralphex/progress/' > .arcignore

if "$ARC2GIT" check-ignore -q -- .ralphex/progress/file.txt 2>/dev/null; then
    pass "check-ignore matches .arcignore pattern"
else
    fail "check-ignore should match .ralphex/progress/ pattern"
fi

if "$ARC2GIT" check-ignore -q -- src/main.go 2>/dev/null; then
    fail "check-ignore should not match src/main.go"
else
    pass "check-ignore exits non-zero for non-ignored path"
fi

cd "$ORIG_DIR"

# ---------------------------------------------------------------------------
echo "=== worktree tests ==="

if "$ARC2GIT" worktree add /tmp/wt branch 2>/dev/null; then
    fail "worktree should fail"
else
    pass "worktree exits non-zero (not supported)"
fi

# ---------------------------------------------------------------------------
echo "=== log tests ==="

> "$MOCK_LOG"
"$ARC2GIT" log trunk..HEAD --oneline >/dev/null 2>&1
if grep -q "log trunk..HEAD --oneline" "$MOCK_LOG"; then
    pass "log passes through to arc"
else
    fail "log: logged '$(cat "$MOCK_LOG")'"
fi

# ---------------------------------------------------------------------------
echo "=== unknown command tests ==="

if "$ARC2GIT" nonexistent 2>/dev/null; then
    fail "unknown command should fail"
else
    pass "unknown command exits non-zero"
fi

# ---------------------------------------------------------------------------
echo ""
echo "Results: $passed passed, $failed failed, $total total"
if [[ $failed -gt 0 ]]; then
    exit 1
fi
```

- [ ] **Step 2: Make executable and run**

```bash
chmod +x scripts/arc2git/arc2git_test.sh
bash scripts/arc2git/arc2git_test.sh
```

Expected: all PASS

- [ ] **Step 3: Fix any failing tests**

If any tests fail due to output format differences, adjust either the script or test expectations.

- [ ] **Step 4: Commit**

```bash
git add scripts/arc2git/arc2git_test.sh
git commit -m "test: add arc2git.sh test suite with mock arc binary"
```

---

### Task 7: Add documentation

**Files:**
- Create: `docs/arc-support.md`

- [ ] **Step 1: Create arc support documentation**

Create `docs/arc-support.md`:

```markdown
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

## Troubleshooting

### "rev-parse: unsupported arguments"

The script only handles the specific rev-parse subcommands ralphex uses. If you see this error, an unsupported variant was called.

### Branch detection fails

Set default_branch = trunk in config. Arc has no origin/HEAD reference, so auto-detection may not work correctly.

### "worktree not supported"

Remove use_worktree = true from config or don't use --worktree flag. Use arc mount with shared object-store for parallel work instead.
```

- [ ] **Step 2: Commit**

```bash
git add docs/arc-support.md
git commit -m "docs: add arc VCS support documentation"
```

---

### Task 8: Update CLAUDE.md and run full verification

**Files:**
- Modify: `CLAUDE.md` (add arc support reference)

- [ ] **Step 1: Add arc support reference to CLAUDE.md**

Add to the "Key Patterns" section, after the existing vcs_command documentation:

```
- Arc VCS support: `scripts/arc2git/arc2git.sh` translation script for Yandex Arc monorepos. Config: `vcs_command = /path/to/arc2git.sh` and `default_branch = trunk`. See `docs/arc-support.md`
```

- [ ] **Step 2: Run full test suite**

Run: `cd /home/p-mosein/ExtraSource/ralphex && make test`
Expected: all PASS

- [ ] **Step 3: Run linter**

Run: `cd /home/p-mosein/ExtraSource/ralphex && make lint`
Expected: no issues

- [ ] **Step 4: Run format check**

Run: `cd /home/p-mosein/ExtraSource/ralphex && make fmt`
Expected: no changes

- [ ] **Step 5: Cross-compile Windows build check**

Run: `cd /home/p-mosein/ExtraSource/ralphex && GOOS=windows GOARCH=amd64 go build ./...`
Expected: builds successfully

- [ ] **Step 6: Run arc2git.sh tests**

Run: `bash scripts/arc2git/arc2git_test.sh`
Expected: all PASS

- [ ] **Step 7: Commit**

```bash
git add CLAUDE.md
git commit -m "docs: add arc VCS support reference to CLAUDE.md"
```
