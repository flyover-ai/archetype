#!/usr/bin/env bash
# Install the pinned tools the kit gate runs.
#
# Versions and checksums come from scripts/pins.env, except yamllint, whose
# pin is scripts/yamllint-requirements.txt, and uv, whose pin is
# template/scripts/pins.env. The yamllint interpreter is
# template/.python-version. A tool already at the pin is left alone. A
# different version elsewhere on PATH is shadowed by the pinned copy in the
# bindir. The pinned copy fails the install when it is the wrong version or
# when another copy would still run first.

set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
cd -- "$root"

# shellcheck source=SCRIPTDIR/pins.env
source "$root/scripts/pins.env"
# shellcheck source=SCRIPTDIR/../template/scripts/pins.env
source "$root/template/scripts/pins.env"

bindir="${HOME}/.local/bin"
mkdir -p "$bindir"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

force_front() {
    dir=$1
    if [ ! -d "$dir" ]; then
        return 0
    fi
    case ":${PATH}:" in
        ":${dir}:"*) ;;
        *)
            rest=$(printf '%s' "$PATH" | awk -v dir="$dir" '
                BEGIN { RS = ":"; ORS = "" }
                $0 == dir || $0 == "" { next }
                {
                    if (out != "") {
                        out = out ":"
                    }
                    out = out $0
                }
                END { print out }
            ')
            PATH="${dir}${rest:+:$rest}"
            export PATH
            hash -r
            ;;
    esac
    if [ -n "${GITHUB_PATH:-}" ] && ! grep -qx "$dir" "$GITHUB_PATH"; then
        printf '%s\n' "$dir" >> "$GITHUB_PATH"
    fi
}

file_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{ print $1 }'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{ print $1 }'
    else
        printf 'missing sha256sum and shasum\n' >&2
        exit 1
    fi
}

version_matches() {
    actual=$1
    expected=$2
    escaped=$(printf '%s' "$expected" | sed 's/[.]/\\./g')
    grep -Eq "(^|[^0-9])${escaped}([^0-9]|$)" <<< "$actual"
}

fetch() {
    url=$1
    dest=$2
    expected=$3
    if ! command -v curl >/dev/null 2>&1; then
        printf 'missing curl\n' >&2
        exit 1
    fi
    curl --proto '=https' --fail --location --silent --show-error \
        --retry 3 --retry-delay 2 --output "$dest" "$url"
    actual=$(file_sha256 "$dest")
    if [ "$actual" != "$expected" ]; then
        printf 'checksum mismatch for %s\n  expected %s\n  actual   %s\n' \
            "$url" "$expected" "$actual" >&2
        exit 1
    fi
}

host_kind() {
    case "$(uname -s)-$(uname -m)" in
        Linux-x86_64) printf '%s\n' linux ;;
        Darwin-arm64) printf '%s\n' darwin ;;
        *)
            printf 'no installer pin for %s %s\n' "$(uname -s)" "$(uname -m)" >&2
            exit 1
            ;;
    esac
}

checksum() {
    case "$1" in
        uv-linux) printf '%s\n' "$UV_SHA256_X86_64_UNKNOWN_LINUX_GNU" ;;
        uv-darwin) printf '%s\n' "$UV_SHA256_AARCH64_APPLE_DARWIN" ;;
        shellcheck-linux) printf '%s\n' "$SHELLCHECK_SHA256_X86_64_UNKNOWN_LINUX_GNU" ;;
        shellcheck-darwin) printf '%s\n' "$SHELLCHECK_SHA256_AARCH64_APPLE_DARWIN" ;;
        actionlint-linux) printf '%s\n' "$ACTIONLINT_SHA256_X86_64_UNKNOWN_LINUX_GNU" ;;
        actionlint-darwin) printf '%s\n' "$ACTIONLINT_SHA256_AARCH64_APPLE_DARWIN" ;;
        *)
            printf 'no checksum named %s\n' "$1" >&2
            exit 1
            ;;
    esac
}

install_archive() {
    url=$1
    sha=$2
    shift 2
    rm -rf "${work}/extract"
    mkdir -p "${work}/extract"
    fetch "$url" "${work}/archive" "$sha"
    case "$url" in
        *.tar.xz) tar -xJf "${work}/archive" -C "${work}/extract" ;;
        *.tar.gz) tar -xzf "${work}/archive" -C "${work}/extract" ;;
        *)
            printf 'unknown archive type: %s\n' "$url" >&2
            exit 1
            ;;
    esac
    for name in "$@"; do
        found=
        while IFS= read -r candidate; do
            found=$candidate
            break
        done < <(find "${work}/extract" -type f -name "$name")
        if [ -z "$found" ]; then
            printf 'archive %s has no %s\n' "$url" "$name" >&2
            exit 1
        fi
        install -m 755 "$found" "${bindir}/${name}"
    done
}

pinned_version() {
    name=$1
    (
        PATH="${bindir}${PATH:+:$PATH}"
        hash -r
        "$name" --version 2>&1 || true
    )
}

ensure_version() {
    name=$1
    expected=$2
    force_front "$bindir"
    hash -r
    pinned="${bindir}/${name}"
    if [ -e "$pinned" ]; then
        found=$(command -v "$name" || true)
        if [ "$found" != "$pinned" ]; then
            printf '%s at %s shadows %s\n' "$name" "${found:-nowhere}" "$pinned" >&2
            exit 1
        fi
    fi
    if ! command -v "$name" >/dev/null 2>&1; then
        printf 'missing %s after install\n' "$name" >&2
        exit 1
    fi
    actual=$("$name" --version 2>&1 || true)
    if ! version_matches "$actual" "$expected"; then
        printf '%s is %s; the pin is %s\n' "$name" "$actual" "$expected" >&2
        exit 1
    fi
}

present_or_install() {
    name=$1
    expected=$2
    pinned="${bindir}/${name}"
    if [ -e "$pinned" ]; then
        actual=$(pinned_version "$name")
        if ! version_matches "$actual" "$expected"; then
            printf '%s at %s is %s; the pin is %s\n' \
                "$name" "$pinned" "$actual" "$expected" >&2
            exit 1
        fi
        return 0
    fi
    if command -v "$name" >/dev/null 2>&1; then
        actual=$("$name" --version 2>&1 || true)
        if version_matches "$actual" "$expected"; then
            return 0
        fi
    fi
    return 1
}

force_front "$bindir"
kind=$(host_kind)
triple=x86_64-unknown-linux-gnu
if [ "$kind" = darwin ]; then
    triple=aarch64-apple-darwin
fi

if ! present_or_install uv "$UV_VERSION"; then
    install_archive \
        "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-${triple}.tar.gz" \
        "$(checksum "uv-${kind}")" uv uvx
fi
ensure_version uv "$UV_VERSION"
if ! command -v uvx >/dev/null 2>&1; then
    printf 'missing uvx\n' >&2
    exit 1
fi

if ! present_or_install shellcheck "$SHELLCHECK_VERSION"; then
    shell_arch=x86_64
    if [ "$kind" = darwin ]; then
        shell_arch=aarch64
    fi
    install_archive \
        "https://github.com/koalaman/shellcheck/releases/download/v${SHELLCHECK_VERSION}/shellcheck-v${SHELLCHECK_VERSION}.${kind}.${shell_arch}.tar.xz" \
        "$(checksum "shellcheck-${kind}")" shellcheck
fi
ensure_version shellcheck "$SHELLCHECK_VERSION"

if ! present_or_install actionlint "$ACTIONLINT_VERSION"; then
    arch=amd64
    if [ "$kind" = darwin ]; then
        arch=arm64
    fi
    install_archive \
        "https://github.com/rhysd/actionlint/releases/download/v${ACTIONLINT_VERSION}/actionlint_${ACTIONLINT_VERSION}_${kind}_${arch}.tar.gz" \
        "$(checksum "actionlint-${kind}")" actionlint
fi
ensure_version actionlint "$ACTIONLINT_VERSION"

yamllint_version=$(sed -n 's/^yamllint==\([0-9.]*\).*/\1/p' scripts/yamllint-requirements.txt | head -n 1)
if [ -z "$yamllint_version" ]; then
    printf 'scripts/yamllint-requirements.txt does not pin yamllint\n' >&2
    exit 1
fi
if ! present_or_install yamllint "$yamllint_version"; then
    python_version=$(tr -d '[:space:]' < template/.python-version)
    if [ -z "$python_version" ]; then
        printf 'template/.python-version is empty\n' >&2
        exit 1
    fi
    uv python install "$python_version"
    venv="${HOME}/.cache/archetype/yamllint"
    uv venv --python "$python_version" --clear "$venv"
    uv pip install --python "${venv}/bin/python" --require-hashes \
        -r scripts/yamllint-requirements.txt
    ln -sfn "${venv}/bin/yamllint" "${bindir}/yamllint"
fi
ensure_version yamllint "$yamllint_version"
