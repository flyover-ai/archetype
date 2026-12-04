#!/usr/bin/env bash
# Check the shape of every file in docs/rulings.
#
# Exit 0 when every ruling file matches the form in docs/rulings/README.md.
# Exit 1 when one does not.

set -euo pipefail

check_one() {
    file=$1
    number=$2
    awk -v number="$number" -v file="$file" '
        function fail(message) {
            printf "%s:%d: %s\n", file, NR, message > "/dev/stderr"
            bad = 1
        }
        function finish_section() {
            if (section == "body" && body == 0) {
                fail("section has no body")
            }
            if (section == "picked" && quoted == 0) {
                fail("Picked has no blockquote")
            }
        }
        BEGIN {
            order[1] = "## Decision"
            order[2] = "### Card"
            order[3] = "### Asked"
            order[4] = "### Picked"
            order[5] = "### Meaning"
            order[6] = "## Effect"
            kind[1] = "shell"
            kind[2] = "body"
            kind[3] = "body"
            kind[4] = "picked"
            kind[5] = "body"
            kind[6] = "body"
            next_heading = 1
            in_decision = 0
            section = ""
            body = 0
            quoted = 0
        }
        {
            if ($0 ~ /\r/) {
                fail("carriage return")
            }
            if ($0 ~ /\/Users\/|\/home\/|\/tmp\/|\/private\/|\/var\/folders\/|file:\/\/|~\// || $0 ~ /[A-Za-z]:\\/) {
                fail("machine-local path")
            }
        }
        NR == 1 {
            if ($0 !~ "^# " number "\\. .+") {
                fail("title must be # " number ". and a summary")
            }
            next
        }
        /^#/ {
            finish_section()
            if (next_heading > 6 || $0 != order[next_heading]) {
                if (next_heading > 6) {
                    fail("unexpected heading")
                } else {
                    fail("expected " order[next_heading])
                }
            } else {
                section = kind[next_heading]
                in_decision = (next_heading < 6)
                body = 0
                quoted = 0
                next_heading++
            }
            next
        }
        {
            if (next_heading == 1 && $0 != "") {
                fail("text before the Decision section")
            }
            if ($0 != "") {
                body = 1
            }
            if (section == "picked" && $0 ~ /^> .+/) {
                quoted = 1
            }
            if (!in_decision && next_heading > 1) {
                if ($0 ~ /^>/) {
                    fail("blockquote outside the Decision section")
                }
                if ($0 ~ /["“”]/) {
                    fail("quotation mark outside the Decision section")
                }
            }
        }
        END {
            if (!bad) {
                finish_section()
            }
            if (next_heading != 7) {
                printf "%s: missing a required section\n", file > "/dev/stderr"
                bad = 1
            }
            if (bad) {
                exit 1
            }
        }
    ' "$file"
}

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
cd -- "$root"

dir=docs/rulings
if [ ! -d "$dir" ]; then
    printf 'missing %s\n' "$dir" >&2
    exit 1
fi
if [ ! -f "$dir/README.md" ]; then
    printf 'missing %s/README.md\n' "$dir" >&2
    exit 1
fi
if [ ! -f "$dir/0000-template.md" ]; then
    printf 'missing %s/0000-template.md\n' "$dir" >&2
    exit 1
fi

readme=$dir/README.md
for word in numbered Decision Card Asked Picked Meaning paraphrase; do
    if ! grep -q "$word" "$readme"; then
        printf '%s does not explain %s\n' "$readme" "$word" >&2
        exit 1
    fi
done

status=0
seen=
for path in "$dir"/*; do
    base=$(basename "$path")
    case "$base" in
        README.md) ;;
        *)
            if [[ ! $base =~ ^[0-9]{4}-[a-z0-9]+(-[a-z0-9]+)*\.md$ ]]; then
                printf 'ruling file name is not NNNN-slug.md: %s\n' "$base" >&2
                status=1
                continue
            fi
            number=${base%%-*}
            case " $seen " in
                *" $number "*)
                    printf 'ruling number %s is reused\n' "$number" >&2
                    status=1
                    ;;
            esac
            seen="$seen $number"
            if ! check_one "$path" "$number"; then
                status=1
            fi
            ;;
    esac
done

case " $seen " in
    *" 0000 "*) ;;
    *)
        printf 'docs/rulings is missing 0000\n' >&2
        status=1
        ;;
esac

exit "$status"
