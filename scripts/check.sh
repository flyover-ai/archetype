#!/usr/bin/env bash
# The kit gate. It renders both languages and runs each child's gate.
#
# Exit codes:
#   0  the gate passed
#   1  a check failed, a tool is missing, or a tool has the wrong version
#   2  the invocation is wrong

set -euo pipefail

work=
finish() {
    status=$?
    if [ -n "${work:-}" ]; then
        rm -rf "$work"
    fi
    if [ "$status" -gt 2 ]; then
        exit 1
    fi
}
trap finish EXIT

if [ "$#" -ne 0 ]; then
    printf '%s\n' 'Usage: scripts/check.sh' >&2
    exit 2
fi

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
cd -- "$root"

# shellcheck source=SCRIPTDIR/pins.env
source "$root/scripts/pins.env"
# shellcheck source=SCRIPTDIR/../template/scripts/pins.env
source "$root/template/scripts/pins.env"

check_pin_drift() {
    copier_min=$(sed -n 's/^_min_copier_version: "\([^"]*\)"/\1/p' copier.yml)
    if [ "$copier_min" != "$COPIER_VERSION" ]; then
        printf 'copier.yml _min_copier_version is %s; the pin is %s\n' \
            "$copier_min" "$COPIER_VERSION" >&2
        exit 1
    fi
    other=$(grep -E '[0-9]+\.[0-9]+\.[0-9]+' copier.yml \
        | grep -v "\"${COPIER_VERSION}\"" || true)
    if [ -n "$other" ]; then
        printf 'copier.yml states a version other than %s\n' "$COPIER_VERSION" >&2
        exit 1
    fi
    flat=$(tr '\n' ' ' < README.md)
    case "$flat" in
        *"pinned at ${COPIER_VERSION}"*) ;;
        *)
            printf 'README.md does not pin Copier at %s\n' "$COPIER_VERSION" >&2
            exit 1
            ;;
    esac
    if ! grep -q "copier@${COPIER_VERSION} copy" README.md \
        || ! grep -q "copier@${COPIER_VERSION} update" README.md; then
        printf 'README.md copier commands do not use %s\n' "$COPIER_VERSION" >&2
        exit 1
    fi
    other=$(grep -oE 'copier@[0-9]+\.[0-9]+\.[0-9]+' README.md \
        | grep -v "copier@${COPIER_VERSION}" || true)
    if [ -n "$other" ]; then
        printf 'README.md states another Copier pin\n' >&2
        exit 1
    fi
    if grep -q '^UV_' scripts/pins.env; then
        printf 'uv is pinned only in template/scripts/pins.env\n' >&2
        exit 1
    fi
    if grep -q 'python install [0-9]' scripts/install-ci.sh \
        || grep -q -- '--python [0-9]' scripts/install-ci.sh; then
        printf 'scripts/install-ci.sh hardcodes a Python version\n' >&2
        exit 1
    fi
}

check_pin_drift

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

require_version() {
    label=$1
    expected=$2
    actual=$3
    if ! version_matches "$actual" "$expected"; then
        printf '%s reports %s; the pin is %s\n' "$label" "$actual" "$expected" >&2
        exit 1
    fi
}

require_cmd uv
require_cmd uvx
require_cmd shellcheck
require_cmd actionlint
require_cmd yamllint
require_cmd git
require_version uv "$UV_VERSION" "$(uv --version 2>&1 || true)"
require_version shellcheck "$SHELLCHECK_VERSION" "$(shellcheck --version 2>&1 || true)"
require_version actionlint "$ACTIONLINT_VERSION" "$(actionlint --version 2>&1 || true)"
yamllint_version=$(sed -n 's/^yamllint==\([0-9.]*\).*/\1/p' scripts/yamllint-requirements.txt | head -n 1)
require_version yamllint "$yamllint_version" "$(yamllint --version 2>&1 || true)"
copier_version=$(uvx "copier@${COPIER_VERSION}" --version 2>&1 || true)
require_version copier "$COPIER_VERSION" "$copier_version"

printf '%s\n' 'shellcheck kit scripts'
shellcheck -x scripts/check.sh scripts/install-ci.sh
printf '%s\n' 'shellcheck template scripts'
shellcheck -x \
    template/scripts/check.sh \
    template/scripts/install-ci.sh \
    template/scripts/coverage-floor.sh \
    template/scripts/check-rulings.sh \
    template/scripts/git-base.sh

printf '%s\n' 'actionlint workflows'
actionlint -no-color .github/workflows/ci.yml
actionlint -no-color template/.github/workflows/ci.yml

printf '%s\n' 'yamllint'
yamllint -c .yamllint.yaml \
    .yamllint.yaml \
    .github/workflows/ci.yml \
    copier.yml \
    template/.github/workflows/ci.yml

render() {
    language=$1
    dest=$2
    rm -rf "$dest"
    printf 'render %s into %s\n' "$language" "$dest"
    uvx "copier@${COPIER_VERSION}" copy --defaults \
        --data project_name='Read Boundary' \
        --data project_slug=read-boundary \
        --data description='Typed file reads for a new Flyover repository.' \
        --data language="$language" \
        --data github_owner=flyover-ai \
        "$root" "$dest"
}

scan_markers() {
    dest=$1
    status=0
    while IFS= read -r file; do
        if grep -q $'\0' "$file" 2>/dev/null; then
            continue
        fi
        # GitHub expressions are ${{ ... }} and are not Copier markers.
        # shellcheck disable=SC2016
        hits=$(sed 's/\${{[^}]*}}//g' "$file" | grep -nE '\{[{%#]' || true)
        if [ -n "$hits" ]; then
            printf 'unrendered template marker in %s\n%s\n' "$file" "$hits" >&2
            status=1
        fi
    done < <(find "$dest" -type f -not -path '*/.git/*')
    if [ "$status" -ne 0 ]; then
        exit 1
    fi
}

require_answers() {
    language=$1
    dest=$2
    answers="$dest/.copier-answers.yml"
    if [ ! -f "$answers" ]; then
        printf 'rendered %s has no .copier-answers.yml\n' "$language" >&2
        exit 1
    fi
    if ! grep -q '^_commit: ' "$answers"; then
        printf 'rendered %s answers omit the template commit\n' "$language" >&2
        exit 1
    fi
    if ! grep -q '^_src_path: ' "$answers"; then
        printf 'rendered %s answers omit the template path\n' "$language" >&2
        exit 1
    fi
}

commit_child() {
    dest=$1
    git -C "$dest" init -b main >/dev/null
    git -C "$dest" add -A
    git -C "$dest" \
        -c user.name='Gregory Gelfond' \
        -c user.email='gregory_gelfond@fastmail.com' \
        commit -m 'Start read boundary' >/dev/null
}

strip_github() {
    name=
    for name in $(env | awk -F= '/^GITHUB_/ { print $1 }'); do
        unset "$name"
    done
}

run_in_child() {
    dest=$1
    shift
    (
        cd "$dest"
        strip_github
        "$@"
    )
}

run_child() {
    language=$1
    dest=$2
    render "$language" "$dest"
    scan_markers "$dest"
    require_answers "$language" "$dest"
    printf 'shellcheck %s child\n' "$language"
    shellcheck -x "$dest"/scripts/*.sh
    printf 'actionlint %s child\n' "$language"
    actionlint -no-color "$dest/.github/workflows/ci.yml"
    printf 'yamllint %s child\n' "$language"
    yamllint -c .yamllint.yaml "$dest/.github/workflows/ci.yml"
    commit_child "$dest"
    printf 'install %s child\n' "$language"
    run_in_child "$dest" bash scripts/install-ci.sh
    printf 'portable %s child\n' "$language"
    run_in_child "$dest" bash scripts/check.sh portable
    printf 'full %s child\n' "$language"
    run_in_child "$dest" bash scripts/check.sh full
    if [ "$language" = python ]; then
        also=$(sed -n 's/^PYTHON_ALSO=//p' "$dest/scripts/pins.env")
        if [ -z "$also" ]; then
            printf 'python pins do not name PYTHON_ALSO\n' >&2
            exit 1
        fi
        printf 'portable %s child on %s\n' "$language" "$also"
        (
            cd "$dest"
            strip_github
            ARCHETYPE_PYTHON="$also" bash scripts/check.sh portable
        )
    fi
    printf 'base ref %s child\n' "$language"
    (
        cd "$dest"
        strip_github
        export GITHUB_BASE_REF=main
        bash scripts/check.sh full
    )
}

work=$(mktemp -d)
# One target directory for every Rust stage. cargo mutants must not write
# into it; the child gate unsets CARGO_TARGET_DIR for that command. When the
# caller already exported a directory, the stages share that one.
if [ -z "${CARGO_TARGET_DIR:-}" ]; then
    export CARGO_TARGET_DIR="${work}/cargo-target"
    mkdir -p "$CARGO_TARGET_DIR"
fi
printf 'rust stages share CARGO_TARGET_DIR %s\n' "$CARGO_TARGET_DIR"
run_child rust "${work}/rust"
unset CARGO_TARGET_DIR
run_child python "${work}/python"
printf '%s\n' 'kit gate passed'
