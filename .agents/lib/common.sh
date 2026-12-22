# Shared helpers for the .agents commands. Source this file; do not run it.
# It never starts Mix by itself. Commands that need Mix run it through run_step.

set -uo pipefail

AGENTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ROOT=$(cd "$AGENTS_DIR/.." && pwd)
RUNS_DIR=${LLMCATALOG_RUNS_DIR:-$ROOT/.agents/runs}
STAMP="$RUNS_DIR/.setup-stamp"
SCHEMA_VERSION=1

die() { echo "error: $*" >&2; exit 2; }

# Prints the help text found in the calling script's leading comment block.
print_help() { awk 'NR == 1 { next } /^$/ { exit } { sub(/^# ?/, ""); print }' "$0"; }

# Prints the SHA-256 of one file (or - for stdin). Uses sha256sum, or shasum on macOS,
# and fails when neither works, so callers never record an empty digest.
sha256() {
  local out
  if command -v sha256sum >/dev/null; then
    out=$(sha256sum "$1") || return 1
  elif command -v shasum >/dev/null; then
    out=$(shasum -a 256 "$1") || return 1
  else
    return 1
  fi
  [[ $out =~ ^[0-9a-f]{64} ]] || return 1
  echo "${out:0:64}"
}

git_sha() { git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown; }

git_dirty() { [ -n "$(git -C "$ROOT" status --porcelain 2>/dev/null)" ] && echo true || echo false; }

# Digest of tracked changes and untracked files, so a dirty result is not reused for other
# edits. Prints "unavailable" when Git or hashing fails; summaries never treat that as current.
worktree_digest() {
  local tmp digest=unavailable
  tmp=$(mktemp) || { echo unavailable; return; }
  if (
    cd "${1:-$ROOT}" || exit 1
    git diff HEAD --binary || exit 1
    files=$(git ls-files -o --exclude-standard -z | tr '\000' '\n') || exit 1
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      printf '%s ' "$f"
      sha256 "$f" || exit 1
    done <<<"$files"
  ) >"$tmp" 2>/dev/null; then
    digest=$(sha256 "$tmp") || digest=unavailable
  fi
  rm -f "$tmp"
  echo "$digest"
}

lock_digest() { sha256 "$ROOT/mix.lock" 2>/dev/null || echo unavailable; }

elixir_version() { elixir --short-version 2>/dev/null || echo missing; }
otp_version() { erl -noshell -eval 'io:put_chars(erlang:system_info(otp_release)), halt().' 2>/dev/null || echo missing; }
node_version() { node --version 2>/dev/null || echo missing; }
vips_version() { pkg-config --modversion vips 2>/dev/null || echo missing; }

# Locked llm_db version and Hex checksum from mix.lock.
llm_db_lock() { sed -n 's/^ *"llm_db": {:hex, :llm_db, "\([^"]*\)", "\([^"]*\)".*/\1 \2/p' "$ROOT/mix.lock"; }

setup_command() {
  echo ".agents/setup${LLMDB_CHECKOUT:+ --local-integration}"
}

checkout_lock_digest() {
  [ -n "${LLMDB_CHECKOUT:-}" ] || return 0
  sha256 "$ROOT/_build/llmdb-checkout.lock" 2>/dev/null || echo unavailable
}

data_source() { [ -n "${LLMDB_CHECKOUT:-}" ] && echo checkout || echo hex; }

checkout_revision() {
  [ -n "${LLMDB_CHECKOUT:-}" ] || return 0
  [ -z "$(git -C "$LLMDB_CHECKOUT" rev-parse --show-prefix 2>/dev/null)" ] || { echo unknown; return; }
  git -C "$LLMDB_CHECKOUT" rev-parse HEAD 2>/dev/null || echo unknown
}

checkout_digest() {
  [ -n "${LLMDB_CHECKOUT:-}" ] || return 0
  worktree_digest "$LLMDB_CHECKOUT"
}

# Inputs that make setup work stale. Resume compares them with the setup stamp.
current_inputs() {
  local lock
  lock=$(llm_db_lock)
  echo "elixir=$(elixir_version)"
  echo "otp=$(otp_version)"
  echo "node=$(node_version)"
  echo "vips=$(vips_version)"
  echo "mix_lock=$(lock_digest)"
  echo "mix_exs=$(sha256 "$ROOT/mix.exs" 2>/dev/null || echo unavailable)"
  echo "tool_versions=$(sha256 "$ROOT/.tool-versions" 2>/dev/null || echo unavailable)"
  echo "llm_db=${lock%% *}"
  echo "data_source=$(data_source)"
  [ -n "${LLMDB_CHECKOUT:-}" ] && echo "llmdb_checkout_lock=$(checkout_lock_digest)"
  [ -n "${LLMDB_CHECKOUT:-}" ] && printf "llmdb_checkout_revision=%s\nllmdb_checkout_digest=%s\n" \
    "$(checkout_revision)" "$(checkout_digest)"
  return 0
}

# Environment shared by every Mix step: the CI test lane, an isolated history
# directory and no SQLite pilot, so runs never read or replace active data.
mix_env() {
  export MIX_ENV=test
  [ "$(uname -s)" = Linux ] && export VIX_COMPILATION_MODE=PLATFORM_PROVIDED_LIBVIPS
  export LLMDB_HISTORY_DIR="$RUN_DIR/history"
  unset CATALOG_SQLITE_PATH CATALOG_SQLITE_MANIFEST CATALOG_SQLITE_MODE
}

# LLMDB_CHECKOUT changes the catalog under test, so it needs an explicit flag.
require_data_source() {
  local local_integration=$1
  if [ -n "${LLMDB_CHECKOUT:-}" ]; then
    [ "$local_integration" = 1 ] || die "LLMDB_CHECKOUT is set. Pass --local-integration to test that checkout, or unset LLMDB_CHECKOUT to test the locked Hex release."
    [ -f "$LLMDB_CHECKOUT/mix.exs" ] || die "LLMDB_CHECKOUT has no mix.exs. Point it at the LLMDB project directory."
  elif [ "$local_integration" = 1 ]; then
    die "--local-integration needs LLMDB_CHECKOUT."
  fi
}

# run_init SCOPE: creates an ignored run directory and records the identity of the inputs.
run_init() {
  SCOPE=$1
  mkdir -p "$RUNS_DIR"
  # One clock reading, such as 20261221T193316.503Z, so run directories sort in start order.
  RUN_DIR="$RUNS_DIR/$(node -e 'console.log(new Date().toISOString().replace(/[-:]/g, ""))')-$SCOPE-$$"
  REL_RUN_DIR=${RUN_DIR#"$ROOT"/}
  mkdir -p "$RUN_DIR/logs"
  : >"$RUN_DIR/steps.tsv"
  FAILED_EXIT=0
  local lock
  lock=$(llm_db_lock)
  {
    echo "schema_version=$SCHEMA_VERSION"
    echo "scope=$SCOPE"
    echo "sha=$(git_sha)"
    echo "dirty=$(git_dirty)"
    echo "worktree_digest=$(worktree_digest)"
    echo "lock_digest=$(lock_digest)"
    echo "started_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "tool.elixir=$(elixir_version)"
    echo "tool.otp=$(otp_version)"
    echo "tool.node=$(node_version)"
    echo "tool.libvips=$(vips_version)"
    echo "data.source=$(data_source)"
    [ "$SCOPE" != setup ] && [ -n "${LLMDB_CHECKOUT:-}" ] && echo "data.llmdb_checkout_lock=$(checkout_lock_digest)"
    echo "data.llm_db_locked_version=${lock%% *}"
    echo "data.llm_db_hex_checksum=${lock##* }"
    [ -n "${LLMDB_CHECKOUT:-}" ] && printf "data.llmdb_checkout_revision=%s\ndata.llmdb_checkout_digest=%s\n" \
      "$(checkout_revision)" "$(checkout_digest)"
  } >"$RUN_DIR/meta.env"
  trap 'run_interrupted' INT TERM
  echo "run: $REL_RUN_DIR ($SCOPE, $(data_source) catalog)"
}

# Milliseconds since the epoch. BSD date has no %N, so use node everywhere.
ms_now() { node -e 'console.log(Date.now())'; }

# run_step NAME KIND COMMAND...: KIND is "test" when the step must prove tests ran.
# The exit code decides failure first. A test step that exits 0 still fails when it ran
# no tests (including all excluded) and is incomplete when no test count can be read.
# Skips the step once an earlier step failed. Output goes to logs/NAME.log.
run_step() {
  local name=$1 kind=$2
  shift 2
  local log="logs/$name.log" cmd="$*"
  if [ "$FAILED_EXIT" != 0 ]; then
    printf '%s\tnot_run\t\t0\t%s\t%s\n' "$name" "$log" "$cmd" >>"$RUN_DIR/steps.tsv"
    return
  fi
  printf '  %-10s ' "$name"
  local start code status=passed
  start=$(ms_now)
  (cd "$ROOT" && "$@") >"$RUN_DIR/$log" 2>&1
  code=$?
  if [ "$code" != 0 ]; then
    status=failed
  elif [ "$kind" = test ]; then
    case $(node "$AGENTS_DIR/lib/summary.mjs" tests "$RUN_DIR/$log") in
      failed) status=failed; echo "test summary reports failures" >>"$RUN_DIR/$log" ;;
      0) status=failed; echo "no tests ran" >>"$RUN_DIR/$log" ;;
      unknown) status=incomplete; echo "no test count found in the output" >>"$RUN_DIR/$log" ;;
    esac
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$status" "$code" "$(($(ms_now) - start))" "$log" "$cmd" >>"$RUN_DIR/steps.tsv"
  [ "$code" = 0 ] && echo "$status" || echo "$status (exit $code)"
  if [ "$status" != passed ]; then
    FAILED_EXIT=$code
    [ "$code" = 0 ] && { [ "$status" = incomplete ] && FAILED_EXIT=3 || FAILED_EXIT=1; }
    echo "    log: $REL_RUN_DIR/$log"
  fi
}

run_interrupted() {
  echo "interrupted" >"$RUN_DIR/interrupted"
  node "$AGENTS_DIR/lib/summary.mjs" write "$RUN_DIR" >/dev/null
  exit 130
}

# Writes summary.json, prints the verdict and exits with the first failure's real exit code.
run_finish() {
  trap - INT TERM
  node "$AGENTS_DIR/lib/summary.mjs" write "$RUN_DIR"
  local code=$?
  [ "$FAILED_EXIT" != 0 ] && exit "$FAILED_EXIT"
  exit "$code"
}
