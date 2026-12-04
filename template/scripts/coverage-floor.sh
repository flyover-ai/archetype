#!/usr/bin/env bash
# Apply the coverage ratchet.
#
# Usage: scripts/coverage-floor.sh PERCENT
#
# PERCENT is the measured line or statement coverage, for example 96.4.
# The required floor is that number truncated toward zero, rounded down to a
# multiple of 5, then reduced by 5, and never below 0. scripts/coverage-floor.txt
# must contain that integer and a trailing newline. When a base revision has
# the file, a smaller integer fails even if a lower measurement would produce it.
#
# Exit 0 when the stored floor is the required floor and is not lower than the
# base revision. Exit 1 when it is not. Exit 2 when the invocation is wrong.

set -euo pipefail

if [ "$#" -ne 1 ]; then
    printf '%s\n' 'Usage: scripts/coverage-floor.sh PERCENT' >&2
    exit 2
fi

percent=$1
case "$percent" in
    '' | *[!0-9.]*)
        printf 'coverage measurement is not a number: %s\n' "$percent" >&2
        exit 1
        ;;
    *.*.*)
        printf 'coverage measurement is not a number: %s\n' "$percent" >&2
        exit 1
        ;;
esac

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
cd -- "$root"

if ! int=$(awk -v p="$percent" 'BEGIN { if (p < 0) exit 1; printf "%d", p }'); then
    printf 'coverage measurement is not a number: %s\n' "$percent" >&2
    exit 1
fi

band=$(((int / 5) * 5))
required=$((band - 5))
if [ "$required" -lt 0 ]; then
    required=0
fi

floor_file=scripts/coverage-floor.txt
if [ ! -f "$floor_file" ]; then
    printf 'missing %s; measurement %s requires %s\n' "$floor_file" "$percent" "$required" >&2
    exit 1
fi

# Command substitution strips trailing newlines, so keep a sentinel byte.
payload=$(cat "$floor_file"; printf x)
payload=${payload%x}
raw=$payload
case "$raw" in
    *$'\n')
        stored=${raw%$'\n'}
        case "$stored" in
            *$'\n'*)
                printf '%s must be a single integer\n' "$floor_file" >&2
                exit 1
                ;;
        esac
        ;;
    *)
        printf '%s must end with a newline\n' "$floor_file" >&2
        exit 1
        ;;
esac

case "$stored" in
    0 | [1-9] | [1-9][0-9]*) ;;
    *)
        printf '%s must be a non-negative integer\n' "$floor_file" >&2
        exit 1
        ;;
esac

status=0
if [ "$stored" -ne "$required" ]; then
    printf 'coverage floor is %s; measurement %s requires %s\n' "$stored" "$percent" "$required" >&2
    printf '%s\n' 'The floor is the measurement truncated toward zero, rounded down to a multiple of 5, then reduced by 5.' >&2
    status=1
fi

# shellcheck source=SCRIPTDIR/git-base.sh
source "$root/scripts/git-base.sh"
token=$(print_git_base)
case "$token" in
    NONE) base_ref= ;;
    ROOT | HEAD) base_ref=HEAD ;;
    *) base_ref=$token ;;
esac
if [ -n "$base_ref" ]; then
    if ! git rev-parse --verify "${base_ref}^{commit}" >/dev/null 2>&1; then
        printf 'coverage base %s is not a commit\n' "$base_ref" >&2
        exit 1
    fi
    if git cat-file -e "${base_ref}:scripts/coverage-floor.txt" 2>/dev/null; then
        if ! base_raw=$(git show "${base_ref}:scripts/coverage-floor.txt"); then
            printf 'could not read the coverage floor at %s\n' "$base_ref" >&2
            exit 1
        fi
        base_stored=$(printf '%s' "$base_raw" | tr -d '[:space:]')
        case "$base_stored" in
            0 | [1-9] | [1-9][0-9]*) ;;
            *)
                printf 'coverage floor at %s is unreadable\n' "$base_ref" >&2
                exit 1
                ;;
        esac
        if [ "$stored" -lt "$base_stored" ]; then
            printf 'coverage floor %s is lower than %s at %s\n' "$stored" "$base_stored" "$base_ref" >&2
            status=1
        fi
    fi
fi

exit "$status"
