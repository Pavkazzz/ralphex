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
        branch=$(arc info --json 2>/dev/null | grep -oE '"branch"\s*:\s*"[^"]*"' | head -1 | cut -d'"' -f4)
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
    elif [[ -n "$base" ]]; then
        # plain diff with base...HEAD range — translate to arc syntax
        # collect non-range args (e.g. --stat)
        diff_args=()
        for arg in "$@"; do
            if [[ "$arg" != *"..."* ]]; then
                diff_args+=("$arg")
            fi
        done
        arc diff "${diff_args[@]}" "$base" HEAD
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
# fetch / pull / rebase (used by finalize prompt)
# ---------------------------------------------------------------------------

fetch)
    arc fetch "$@"
    ;;

pull)
    arc pull "$@"
    ;;

rebase)
    arc rebase "$@"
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
