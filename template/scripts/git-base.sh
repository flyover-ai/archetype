#!/usr/bin/env bash
# Resolve the revision a gate compares against.
#
# Prints one token and nothing else:
#   NONE  there is no commit to compare with
#   ROOT  HEAD has no parent
#   HEAD  HEAD is the base branch, so the committed tree is the baseline
#   other a commit-ish (main, origin/*, or ARCHETYPE_BASE_REF)

print_git_base() {
    if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        printf 'NONE\n'
        return 0
    fi
    if ! git rev-parse --verify HEAD >/dev/null 2>&1; then
        printf 'NONE\n'
        return 0
    fi
    if [ -n "${ARCHETYPE_BASE_REF:-}" ]; then
        printf '%s\n' "$ARCHETYPE_BASE_REF"
        return 0
    fi
    if [ -n "${GITHUB_BASE_REF:-}" ]; then
        printf 'origin/%s\n' "$GITHUB_BASE_REF"
        return 0
    fi
    if git rev-parse --verify main >/dev/null 2>&1 \
        && [ "$(git rev-parse HEAD)" != "$(git rev-parse main)" ]; then
        printf 'main\n'
        return 0
    fi
    if git rev-parse --verify 'HEAD^' >/dev/null 2>&1; then
        printf 'HEAD\n'
        return 0
    fi
    printf 'ROOT\n'
}
