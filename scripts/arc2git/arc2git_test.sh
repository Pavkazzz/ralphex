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
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT

MOCK_ARC="$TEST_DIR/arc"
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

export PATH="$TEST_DIR:$PATH"
export MOCK_LOG="$TEST_DIR/arc.log"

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
cd "$TEST_DIR"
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
echo "=== diff three-dot range tests ==="

> "$MOCK_LOG"
"$ARC2GIT" diff --stat trunk...HEAD >/dev/null 2>&1
if grep -q "diff --stat trunk HEAD" "$MOCK_LOG"; then
    pass "diff --stat trunk...HEAD translates to arc diff --stat trunk HEAD"
else
    fail "diff --stat trunk...HEAD: logged '$(cat "$MOCK_LOG")'"
fi

> "$MOCK_LOG"
"$ARC2GIT" diff trunk...HEAD >/dev/null 2>&1
if grep -q "diff trunk HEAD" "$MOCK_LOG"; then
    pass "diff trunk...HEAD translates to arc diff trunk HEAD"
else
    fail "diff trunk...HEAD: logged '$(cat "$MOCK_LOG")'"
fi

> "$MOCK_LOG"
"$ARC2GIT" diff >/dev/null 2>&1
if grep -q "^diff$" "$MOCK_LOG"; then
    pass "diff without range passes through"
else
    fail "diff without range: logged '$(cat "$MOCK_LOG")'"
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
