#!/usr/bin/env bash
# The gate. The same script runs locally and in hosted CI.
#
# Usage: scripts/check.sh [portable|default|full]
#
# portable (the default) is the check a change must pass.
# full adds mutation testing.
#
# Exit codes:
#   0  the gate passed
#   1  a check failed, a tool is missing, or a tool has the wrong version
#   2  the invocation is wrong

set -euo pipefail

pyproject_backup=
finish() {
    status=$?
    if [ -n "${pyproject_backup:-}" ] && [ -f "${pyproject_backup}" ]; then
        cp "${pyproject_backup}" pyproject.toml
        rm -f "${pyproject_backup}"
    fi
    if [ "$status" -gt 2 ]; then
        exit 1
    fi
}
trap finish EXIT

if [ "$#" -gt 1 ]; then
    printf '%s\n' 'Usage: scripts/check.sh [portable|default|full]' >&2
    exit 2
fi

mode=${1:-portable}
case "$mode" in
    portable | default) mode=portable ;;
    full) ;;
    *)
        printf 'unknown mode %s\n' "$mode" >&2
        printf '%s\n' 'Usage: scripts/check.sh [portable|default|full]' >&2
        exit 2
        ;;
esac

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
cd -- "$root"

if [ ! -f scripts/language ]; then
    printf 'missing scripts/language\n' >&2
    exit 1
fi
language=$(tr -d '[:space:]' < scripts/language)
case "$language" in
    rust | python) ;;
    *)
        printf 'scripts/language must be rust or python, not %s\n' "$language" >&2
        exit 1
        ;;
esac

# shellcheck source=SCRIPTDIR/pins.env
source "$root/scripts/pins.env"
# shellcheck source=SCRIPTDIR/git-base.sh
source "$root/scripts/git-base.sh"

require_cmd() {
    if ! command -v "$1" >/dev/null 2>&1; then
        printf 'missing %s\n' "$1" >&2
        exit 1
    fi
}

version_matches() {
    actual=$1
    expected=$2
    escaped=$(printf '%s' "$expected" | sed 's/[.]/\\./g')
    grep -Eq "(^|[^0-9])${escaped}([^0-9]|$)" <<< "$actual"
}

tool_version() {
    case "$1" in
        cargo-llvm-cov) cargo llvm-cov --version 2>&1 || true ;;
        cargo-mutants) cargo mutants --version 2>&1 || true ;;
        *) "$1" --version 2>&1 || true ;;
    esac
}

require_version() {
    label=$1
    expected=$2
    actual=$3
    if [ -z "$expected" ]; then
        printf 'no pin for %s\n' "$label" >&2
        exit 1
    fi
    if ! version_matches "$actual" "$expected"; then
        printf '%s reports %s; the pin is %s\n' "$label" "$actual" "$expected" >&2
        exit 1
    fi
}

py_pin() {
    name=$1
    sed -n "s/.*\"${name}==\\([0-9][0-9.]*\\)\".*/\\1/p" pyproject.toml | head -n 1
}

changed_paths() {
    token=$(print_git_base)
    case "$token" in
        NONE)
            if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
                git ls-files --others --exclude-standard
            elif [ -d crates ]; then
                find crates -type f -path 'crates/*/src/*.rs'
            fi
            ;;
        ROOT)
            git diff-tree --no-commit-id --name-only -r --root HEAD
            git ls-files --others --exclude-standard
            ;;
        HEAD)
            git diff --name-only 'HEAD^'
            git ls-files --others --exclude-standard
            ;;
        *)
            if ! git rev-parse --verify "${token}^{commit}" >/dev/null 2>&1; then
                printf 'mutation base %s is not a commit\n' "$token" >&2
                exit 1
            fi
            git diff --name-only "$token"
            git ls-files --others --exclude-standard
            ;;
    esac
}

scan_rust_boundary() {
    status=0
    while IFS= read -r file; do
        case "$file" in
            crates/*/src/boundary.rs) continue ;;
        esac
        if grep -n 'clippy::disallowed_methods' "$file"; then
            printf 'the read-boundary expect is only valid in %s\n' \
                'crates/*/src/boundary.rs' >&2
            status=1
        fi
    done < <(find crates -type f -name '*.rs')
    if [ "$status" -ne 0 ]; then
        exit 1
    fi
}

scan_python_reads() {
    helper=
    for candidate in src/*/read.py; do
        if [ -f "$candidate" ]; then
            if [ -n "$helper" ]; then
                printf 'more than one read boundary: %s and %s\n' "$helper" "$candidate" >&2
                exit 1
            fi
            helper=$candidate
        fi
    done
    if [ -z "$helper" ]; then
        printf 'missing src/*/read.py\n' >&2
        exit 1
    fi
    status=0
    while IFS= read -r file; do
        if [ "$file" = "$helper" ]; then
            continue
        fi
        if grep -nE 'open\(|\.read_text\(|\.read_bytes\(' "$file"; then
            printf 'bare read outside %s\n' "$helper" >&2
            status=1
        fi
    done < <(find src tests -type f -name '*.py')
    if [ "$status" -ne 0 ]; then
        exit 1
    fi
}

rust_coverage_percent() {
    require_cmd python3
    mkdir -p target
    cargo llvm-cov --locked --workspace --all-features \
        --summary-only --json --output-path target/coverage.json >&2
    python3 -c 'import json,sys; data=json.load(sys.stdin); print(data["data"][0]["totals"]["lines"]["percent"])' \
        < target/coverage.json
}

list_lines() {
    file=$1
    if [ -f "$file" ]; then
        awk 'NF { n++ } END { print n + 0 }' "$file"
    else
        printf '0\n'
    fi
}

check_survivor_ids() {
    got=$1
    want=$(mktemp)
    if [ ! -f scripts/mutants-survivors.txt ]; then
        printf 'missing scripts/mutants-survivors.txt\n' >&2
        rm -f "$got"
        exit 1
    fi
    awk '
        /^[[:space:]]*#/ { next }
        /^[[:space:]]*$/ { next }
        {
            tab = index($0, "\t")
            if (tab == 0) {
                printf "survivor line has no argument tab: %s\n", $0 > "/dev/stderr"
                exit 1
            }
            id = substr($0, 1, tab - 1)
            reason = substr($0, tab + 1)
            if (reason == "") {
                printf "survivor %s has no argument\n", id > "/dev/stderr"
                exit 1
            }
            if (seen[id]++) {
                printf "survivor %s is listed twice\n", id > "/dev/stderr"
                exit 1
            }
            print id
        }
    ' scripts/mutants-survivors.txt | sort > "$want"
    if ! diff -u "$want" "$got"; then
        printf 'scripts/mutants-survivors.txt does not match the mutants that survived\n' >&2
        rm -f "$got" "$want"
        exit 1
    fi
    rm -f "$got" "$want"
}

# cargo-mutants copies the tree and builds in that copy, then deletes the copy.
# Cargo sends those builds to CARGO_TARGET_DIR when it is set, and a later
# cargo test can run the mutant. Unset it so the copy's own target is used.
run_cargo_mutants() {
    printf '%s\n' 'cargo mutants builds in its copy, not CARGO_TARGET_DIR'
    (
        unset CARGO_TARGET_DIR
        cargo mutants "$@"
    )
}

rerun_rust_mutant() {
    name=$1
    rust_verdict=
    escaped=$(python3 -c 'import re,sys; print("^" + re.escape(sys.argv[1]) + "$")' "$name")
    try=1
    while [ "$try" -le 3 ]; do
        fresh=$(mktemp -d)
        printf 'isolated rerun %s try %s\n' "$name" "$try"
        set +e
        run_cargo_mutants --colors=never --timeout-multiplier 10 --minimum-test-timeout 1 \
            --re "$escaped" --cargo-arg=--locked -o "$fresh"
        set -e
        timeouts=$(list_lines "$fresh/mutants.out/timeout.txt")
        caught=$(list_lines "$fresh/mutants.out/caught.txt")
        missed=$(list_lines "$fresh/mutants.out/missed.txt")
        rm -rf "$fresh"
        if [ "$timeouts" -gt 0 ] || [ "$caught" -gt 0 ]; then
            printf 'isolated rerun settled %s as killed\n' "$name"
            rust_verdict=killed
            return 0
        fi
        if [ "$missed" -gt 0 ]; then
            printf 'isolated rerun settled %s as survived\n' "$name"
            rust_verdict=survived
            return 0
        fi
        printf 'isolated rerun of %s try %s had no verdict\n' "$name" "$try" >&2
        try=$((try + 1))
    done
    rust_verdict=undecided
}

run_rust_mutants() {
    require_cmd cargo-mutants
    require_version cargo-mutants "$CARGO_MUTANTS_VERSION" "$(tool_version cargo-mutants)"
    list=$(mktemp)
    changed_paths | sort -u | while IFS= read -r path; do
        case "$path" in
            crates/*/src/*.rs)
                if [ -f "$path" ]; then
                    printf '%s\n' "$path"
                fi
                ;;
        esac
    done > "$list"
    if [ ! -s "$list" ]; then
        printf '%s\n' 'no changed library sources; cargo mutants has nothing to examine'
        rm -f "$list"
        return 0
    fi
    args=()
    while IFS= read -r path; do
        args+=(--file "$path")
    done < "$list"
    rm -f "$list"
    printf '%s\n' 'cleared mutants.out before cargo mutants'
    rm -rf mutants.out mutants.out.old
    set +e
    run_cargo_mutants --colors=never --cargo-arg=--locked "${args[@]}"
    code=$?
    set -e
    if [ ! -f mutants.out/missed.txt ] || [ ! -f mutants.out/timeout.txt ]; then
        printf 'cargo mutants exited %s and wrote no outcomes\n' "$code" >&2
        exit 1
    fi
    got=$(mktemp)
    awk 'NF { print }' mutants.out/missed.txt | sort -u > "$got"
    while IFS= read -r name || [ -n "$name" ]; do
        [ -n "$name" ] || continue
        rerun_rust_mutant "$name"
        case "$rust_verdict" in
            killed) ;;
            survived) printf '%s\n' "$name" >> "$got" ;;
            undecided)
                printf 'mutant %s is undecided\n' "$name" >&2
                rm -f "$got"
                exit 1
                ;;
            *)
                printf 'mutant %s is undecided\n' "$name" >&2
                rm -f "$got"
                exit 1
                ;;
        esac
    done < mutants.out/timeout.txt
    sort -u -o "$got" "$got"
    check_survivor_ids "$got"
}

python_coverage_percent() {
    mkdir -p target
    uv run coverage json -o target/coverage.json >&2
    uv run python -c 'import json,sys; print(json.load(sys.stdin)["totals"]["percent_covered"])' \
        < target/coverage.json
}

point_mutants_dir() {
    dest=$1
    pyproject_backup=$(mktemp)
    cp pyproject.toml "$pyproject_backup"
    uv run python -c '
import pathlib, sys
dest = sys.argv[1]
path = pathlib.Path("pyproject.toml")
text = path.read_text()
needle = "mutants_dir = \"mutants\""
if needle not in text:
    raise SystemExit("pyproject.toml does not name mutants_dir")
path.write_text(text.replace(needle, "mutants_dir = \"%s\"" % dest, 1))
' "$dest"
}

mutmut_rows() {
    awk '
        /^[[:space:]]/ && /: / {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            id = line
            sub(/: [^:]*$/, "", id)
            status = line
            sub(/^.*: /, "", status)
            printf "%s\t%s\n", id, status
        }
    ' "$1"
}

rerun_python_mutant() {
    id=$1
    limit=$2
    python_verdict=
    try=1
    while [ "$try" -le 3 ]; do
        rm -rf "$mutdir"
        printf 'isolated rerun %s try %s\n' "$id" "$try"
        set +e
        uv run python - "$limit" uv run mutmut run "$id" <<'PY'
import os
import signal
import subprocess
import sys

limit = float(sys.argv[1])
cmd = sys.argv[2:]
proc = subprocess.Popen(cmd, start_new_session=True)
try:
    rc = proc.wait(timeout=limit)
except subprocess.TimeoutExpired:
    os.killpg(proc.pid, signal.SIGKILL)
    proc.wait()
    rc = 124
sys.exit(rc)
PY
        rc=$?
        set -e
        if [ "$rc" -eq 124 ]; then
            printf 'isolated rerun settled %s as killed\n' "$id"
            python_verdict=killed
            return 0
        fi
        mkdir -p target
        uv run mutmut results > target/mutmut-isolated.txt
        status=$(mutmut_rows target/mutmut-isolated.txt | awk -F '\t' -v id="$id" '$1 == id { print $2; exit }')
        case "$status" in
            killed | "caught by type check")
                printf 'isolated rerun settled %s as killed\n' "$id"
                python_verdict=killed
                return 0
                ;;
            survived)
                printf 'isolated rerun settled %s as survived\n' "$id"
                python_verdict=survived
                return 0
                ;;
            timeout)
                printf 'isolated rerun settled %s as killed\n' "$id"
                python_verdict=killed
                return 0
                ;;
            *)
                printf 'isolated rerun of %s try %s had no verdict (%s)\n' \
                    "$id" "$try" "${status:-exit ${rc}}" >&2
                ;;
        esac
        try=$((try + 1))
    done
    python_verdict=undecided
}

run_mutmut() {
    require_version mutmut "$(py_pin mutmut)" "$(uv run mutmut --version 2>&1 || true)"
    tag=$(uv run python -c 'import sys; print("%d.%d" % sys.version_info[:2])')
    mutdir="mutants-py${tag}"
    case "$mutdir" in
        mutants-py[0-9]*.[0-9]*) ;;
        *)
            printf 'refusing mutants dir %s\n' "$mutdir" >&2
            exit 1
            ;;
    esac
    point_mutants_dir "$mutdir"
    printf 'cleared %s before mutmut\n' "$mutdir"
    rm -rf "$mutdir" mutants mutants-py*
    start=$(date +%s)
    uv run pytest -q
    elapsed=$(( $(date +%s) - start ))
    if [ "$elapsed" -lt 1 ]; then
        elapsed=1
    fi
    limit=$((elapsed * 10))
    printf 'clean suite %ss; isolated limit %ss\n' "$elapsed" "$limit"
    set +e
    uv run mutmut run
    code=$?
    set -e
    if [ -d mutants ] && [ ! -d "$mutdir" ]; then
        printf 'mutmut wrote mutants/ instead of %s\n' "$mutdir" >&2
        exit 1
    fi
    mkdir -p target
    if ! uv run mutmut results > target/mutmut-results.txt; then
        printf 'mutmut results failed\n' >&2
        exit 1
    fi
    if [ "$code" -ne 0 ] && [ ! -s target/mutmut-results.txt ]; then
        printf 'mutmut run exited %s and reported no results\n' "$code" >&2
        exit 1
    fi
    got=$(mktemp)
    : > "$got"
    while IFS="$(printf '\t')" read -r id status; do
        [ -n "$id" ] || continue
        case "$status" in
            killed | skipped | "caught by type check") ;;
            survived) printf '%s\n' "$id" >> "$got" ;;
            timeout | suspicious)
                rerun_python_mutant "$id" "$limit"
                case "$python_verdict" in
                    killed) ;;
                    survived) printf '%s\n' "$id" >> "$got" ;;
                    *)
                        printf 'mutant %s is undecided\n' "$id" >&2
                        rm -f "$got"
                        exit 1
                        ;;
                esac
                ;;
            *)
                printf 'mutant %s is undecided (%s)\n' "$id" "$status" >&2
                rm -f "$got"
                exit 1
                ;;
        esac
    done <<EOF
$(mutmut_rows target/mutmut-results.txt)
EOF
    sort -u -o "$got" "$got"
    check_survivor_ids "$got"
}

check_rust() {
    require_cmd rustup
    require_cmd rustc
    require_cmd cargo
    require_cmd python3
    require_version rustup "$RUSTUP_VERSION" "$(tool_version rustup)"
    channel=$(sed -n 's/^channel = "\([^"]*\)"/\1/p' rust-toolchain.toml)
    require_version rustc "$channel" "$(tool_version rustc)"
    require_cmd cargo-llvm-cov
    require_version cargo-llvm-cov "$CARGO_LLVM_COV_VERSION" "$(tool_version cargo-llvm-cov)"
    if ! command -v rustfmt >/dev/null 2>&1 && ! cargo fmt --version >/dev/null 2>&1; then
        printf 'missing rustfmt\n' >&2
        exit 1
    fi
    if ! cargo clippy --version >/dev/null 2>&1; then
        printf 'missing clippy\n' >&2
        exit 1
    fi
    bash scripts/check-rulings.sh
    scan_rust_boundary
    cargo fmt --all -- --check
    cargo clippy --locked --workspace --all-targets --all-features -- -D warnings
    cargo test --locked --workspace --all-targets --all-features
    RUSTDOCFLAGS='-D warnings' cargo doc --locked --workspace --no-deps --all-features
    percent=$(rust_coverage_percent)
    bash scripts/coverage-floor.sh "$percent"
    if [ "$mode" = full ]; then
        run_rust_mutants
    fi
}

check_python() {
    require_cmd uv
    require_version uv "$UV_VERSION" "$(tool_version uv)"
    if [ -n "${ARCHETYPE_PYTHON:-}" ]; then
        export UV_PYTHON="$ARCHETYPE_PYTHON"
    fi
    uv sync --locked --all-groups
    if ! uv run python -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 14) else 1)'; then
        printf 'Python is older than 3.14: %s\n' "$(uv run python --version 2>&1 || true)" >&2
        exit 1
    fi
    if [ -n "${ARCHETYPE_PYTHON:-}" ]; then
        actual=$(uv run python -c 'import sys; print("%d.%d.%d" % sys.version_info[:3])')
        case "$actual" in
            "$ARCHETYPE_PYTHON") ;;
            *)
                printf 'expected Python %s, running %s\n' "$ARCHETYPE_PYTHON" "$actual" >&2
                exit 1
                ;;
        esac
    fi
    for tool in ruff mypy pyright pytest coverage mutmut; do
        require_version "$tool" "$(py_pin "$tool")" "$(uv run "$tool" --version 2>&1 || true)"
    done
    require_version hypothesis "$(py_pin hypothesis)" \
        "$(uv run python -c 'import hypothesis; print(hypothesis.__version__)')"
    require_version import-linter "$(py_pin import-linter)" \
        "$(uv run lint-imports --version 2>&1 || true)"
    bash scripts/check-rulings.sh
    scan_python_reads
    uv run ruff format --check .
    uv run ruff check --no-fix .
    uv run mypy
    uv run pyright
    uv run lint-imports
    uv run coverage run -m pytest
    percent=$(python_coverage_percent)
    bash scripts/coverage-floor.sh "$percent"
    if [ "$mode" = full ]; then
        run_mutmut
    fi
}

case "$language" in
    rust) check_rust ;;
    python) check_python ;;
esac
