#!/usr/bin/env bash
# Install the pinned tools the gate runs.
#
# Versions and checksums come from scripts/pins.env and, for Rust, from
# rust-toolchain.toml. A tool already at the pin is left alone. A different
# version elsewhere on PATH is shadowed by the pinned copy. The pinned copy
# fails the install when it is the wrong version or when another copy would
# still run first.

set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
cd -- "$root"

if [ ! -f scripts/language ]; then
    printf 'missing scripts/language\n' >&2
    exit 1
fi
language=$(tr -d '[:space:]' < scripts/language)

# shellcheck source=SCRIPTDIR/pins.env
source "$root/scripts/pins.env"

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

install_dir_of() {
    case "$1" in
        rustup) printf '%s\n' "${HOME}/.cargo/bin" ;;
        *) printf '%s\n' "$bindir" ;;
    esac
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

tool_version() {
    case "$1" in
        cargo-llvm-cov) cargo llvm-cov --version 2>&1 || true ;;
        cargo-mutants) cargo mutants --version 2>&1 || true ;;
        *) "$1" --version 2>&1 || true ;;
    esac
}

version_matches() {
    actual=$1
    expected=$2
    escaped=$(printf '%s' "$expected" | sed 's/[.]/\\./g')
    grep -Eq "(^|[^0-9])${escaped}([^0-9]|$)" <<< "$actual"
}

require_curl() {
    if ! command -v curl >/dev/null 2>&1; then
        printf 'missing curl\n' >&2
        exit 1
    fi
    if ! command -v tar >/dev/null 2>&1; then
        printf 'missing tar\n' >&2
        exit 1
    fi
}

fetch() {
    url=$1
    dest=$2
    expected=$3
    require_curl
    curl --proto '=https' --fail --location --silent --show-error \
        --retry 3 --retry-delay 2 --output "$dest" "$url"
    actual=$(file_sha256 "$dest")
    if [ "$actual" != "$expected" ]; then
        printf 'checksum mismatch for %s\n  expected %s\n  actual   %s\n' \
            "$url" "$expected" "$actual" >&2
        exit 1
    fi
}

host_triple() {
    os=$(uname -s)
    arch=$(uname -m)
    case "${os}-${arch}" in
        Linux-x86_64) printf '%s\n' x86_64-unknown-linux-gnu ;;
        Darwin-arm64) printf '%s\n' aarch64-apple-darwin ;;
        *)
            printf 'no installer pin for %s %s\n' "$os" "$arch" >&2
            exit 1
            ;;
    esac
}

checksum() {
    name=$1
    case "$name" in
        rustup-linux) printf '%s\n' "$RUSTUP_SHA256_X86_64_UNKNOWN_LINUX_GNU" ;;
        rustup-darwin) printf '%s\n' "$RUSTUP_SHA256_AARCH64_APPLE_DARWIN" ;;
        llvm-cov-linux) printf '%s\n' "$CARGO_LLVM_COV_SHA256_X86_64_UNKNOWN_LINUX_GNU" ;;
        llvm-cov-darwin) printf '%s\n' "$CARGO_LLVM_COV_SHA256_AARCH64_APPLE_DARWIN" ;;
        uv-linux) printf '%s\n' "$UV_SHA256_X86_64_UNKNOWN_LINUX_GNU" ;;
        uv-darwin) printf '%s\n' "$UV_SHA256_AARCH64_APPLE_DARWIN" ;;
        *)
            printf 'no checksum named %s\n' "$name" >&2
            exit 1
            ;;
    esac
}

host_checksum() {
    kind=$1
    case "$triple" in
        x86_64-unknown-linux-gnu) checksum "${kind}-linux" ;;
        aarch64-apple-darwin) checksum "${kind}-darwin" ;;
        *)
            printf 'no checksum for %s on %s\n' "$kind" "$triple" >&2
            exit 1
            ;;
    esac
}

install_from_archive() {
    url=$1
    sha=$2
    shift 2
    archive="${work}/archive"
    rm -rf "${work}/extract"
    mkdir -p "${work}/extract"
    fetch "$url" "$archive" "$sha"
    case "$url" in
        *.tar.xz) tar -xJf "$archive" -C "${work}/extract" ;;
        *.tar.gz | *.crate) tar -xzf "$archive" -C "${work}/extract" ;;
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
    dest=$(install_dir_of "$name")
    (
        PATH="${dest}${PATH:+:$PATH}"
        hash -r
        tool_version "$name"
    )
}

ensure_version() {
    name=$1
    expected=$2
    dest=$(install_dir_of "$name")
    force_front "$bindir"
    force_front "$dest"
    hash -r
    pinned="${dest}/${name}"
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
    actual=$(tool_version "$name")
    if ! version_matches "$actual" "$expected"; then
        printf '%s is %s; the pin is %s\n' "$name" "$actual" "$expected" >&2
        exit 1
    fi
}

present_or_install() {
    name=$1
    expected=$2
    dest=$(install_dir_of "$name")
    pinned="${dest}/${name}"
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
        actual=$(tool_version "$name")
        if version_matches "$actual" "$expected"; then
            return 0
        fi
    fi
    return 1
}

force_front "$bindir"
force_front "${HOME}/.cargo/bin"
triple=$(host_triple)

install_rust() {
    if ! present_or_install rustup "$RUSTUP_VERSION"; then
        sha=$(host_checksum rustup)
        fetch "https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/${triple}/rustup-init" \
            "${work}/rustup-init" "$sha"
        chmod 755 "${work}/rustup-init"
        "${work}/rustup-init" -y --no-modify-path --default-toolchain none --profile minimal
        force_front "${HOME}/.cargo/bin"
    fi
    ensure_version rustup "$RUSTUP_VERSION"
    rustup show >/dev/null
    if ! present_or_install cargo-llvm-cov "$CARGO_LLVM_COV_VERSION"; then
        sha=$(host_checksum llvm-cov)
        install_from_archive \
            "https://github.com/taiki-e/cargo-llvm-cov/releases/download/v${CARGO_LLVM_COV_VERSION}/cargo-llvm-cov-${triple}.tar.gz" \
            "$sha" cargo-llvm-cov
    fi
    ensure_version cargo-llvm-cov "$CARGO_LLVM_COV_VERSION"
    if ! present_or_install cargo-mutants "$CARGO_MUTANTS_VERSION"; then
        case "$triple" in
            x86_64-unknown-linux-gnu)
                install_from_archive \
                    "https://github.com/sourcefrog/cargo-mutants/releases/download/v${CARGO_MUTANTS_VERSION}/cargo-mutants-${triple}.tar.gz" \
                    "$CARGO_MUTANTS_SHA256_X86_64_UNKNOWN_LINUX_GNU" cargo-mutants
                ;;
            aarch64-apple-darwin)
                install_from_archive \
                    "https://static.crates.io/crates/cargo-mutants/cargo-mutants-${CARGO_MUTANTS_VERSION}.crate" \
                    "$CARGO_MUTANTS_CRATE_SHA256" 
                crate_dir="${work}/extract/cargo-mutants-${CARGO_MUTANTS_VERSION}"
                if [ ! -f "${crate_dir}/Cargo.toml" ]; then
                    printf 'cargo-mutants crate did not extract\n' >&2
                    exit 1
                fi
                cargo install --locked --path "$crate_dir" --root "${HOME}/.local" --force
                ;;
            *)
                printf 'no cargo-mutants installer for %s\n' "$triple" >&2
                exit 1
                ;;
        esac
    fi
    ensure_version cargo-mutants "$CARGO_MUTANTS_VERSION"
}

install_python() {
    if ! present_or_install uv "$UV_VERSION"; then
        sha=$(host_checksum uv)
        install_from_archive \
            "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-${triple}.tar.gz" \
            "$sha" uv uvx
    fi
    ensure_version uv "$UV_VERSION"
    if ! command -v uvx >/dev/null 2>&1; then
        printf 'missing uvx\n' >&2
        exit 1
    fi
    default_python=$(tr -d '[:space:]' < .python-version)
    uv python install "$default_python"
    if [ -n "${PYTHON_ALSO:-}" ]; then
        uv python install "$PYTHON_ALSO"
    fi
}

case "$language" in
    rust) install_rust ;;
    python) install_python ;;
    *)
        printf 'scripts/language must be rust or python, not %s\n' "$language" >&2
        exit 1
        ;;
esac
