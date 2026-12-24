#!/usr/bin/env bash
#
# gen-def.sh — translate a Dockerfile into an Apptainer definition file.
#
#   tools/gen-def.sh DOCKERFILE STUB > FILE.def
#
# The two image formats are built from one list of steps (APPTAINER-PLAN.md,
# section 5.2). The Dockerfile is the list; this turns it into the %post and
# %environment of a definition file, and STUB (src/assets/<agent>.def.in),
# which is written by hand, puts around them what only Apptainer needs.
# tools/build.sh calls this and commits the result as install/<agent>.def.
# Nobody edits that file, and nothing ships this script: it runs here only.
#
# What becomes of each Dockerfile instruction:
#   FROM image     Bootstrap: docker / From: image
#   RUN body       one step of %post, the body untouched, made fatal (below)
#   ENV N=v ...    an export at the same point in %post, and the last value
#                  given to each name in %environment
#   ARG N=default  an export at the same point in %post, as Docker gives a
#                  RUN its build arguments
#   USER, WORKDIR, ENTRYPOINT, CMD
#                  dropped: a session runs as whoever starts it, in the
#                  project, and %runscript does the entrypoint's job
#   a comment      travels with the step below it
#   anything else  stops the translation. A step the image needs must not
#                  vanish quietly, and that includes an unmarked COPY.
#
# A line `# @docker-only: <reason>` marks the instructions below it, up to
# the next blank line, as Docker's alone. They leave nothing behind, and
# neither do the comments directly above the marker, which explain a step
# that is not here. A marker without a reason stops the translation.
#
# Every RUN body becomes
#
#     ( body
#     )
#     [ $? -eq 0 ] || exit 1
#
# and not `( body ) || exit 1`. A Dockerfile's `RUN a && b` fails the build
# when `a` fails; in a shell script under `set -e` it does not. And a
# subshell on the left of `||` runs with `-e` ignored whatever the body sets,
# so the short form lets a `set -e; a; b` body run on past a failure and
# reports the status of `b`. Measured: that builds a broken image and exits 0.
#
# In the stub, four lines are replaced:
#   # @from          the Bootstrap and From lines
#   # @steps         the translated steps
#   # @environment   the exports for %environment
#   # @file PATH     the contents of src/PATH, in which the same four work
#
# bash 3.2 and BSD awk: the macOS CI job runs tools/build.sh.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SRC="$ROOT/src"

die() { printf 'gen-def: %s\n' "$*" >&2; exit 1; }

[ $# -eq 2 ] || die "usage: gen-def.sh DOCKERFILE STUB"
DOCKERFILE=$1
STUB=$2
[ -f "$DOCKERFILE" ] || die "no such file: $DOCKERFILE"
[ -f "$STUB" ] || die "no such file: $STUB"

# One pass over the Dockerfile, printing the part asked for with -v want=:
# from, steps or environment.
# shellcheck disable=SC2016  # an awk program: its $ are awk's
TRANSLATE='
function fail(msg) {
    printf "gen-def: %s:%d: %s\n", FILENAME, NR, msg > "/dev/stderr"
    failed = 1
    exit 1
}

# Lines of %post, held back so that a blank line is never first or last, and
# never doubled.
function emit(line) {
    if (want != "steps") return
    if (line == "") { if (nout > 0) gap = 1; return }
    if (gap) print ""
    gap = 0
    print line
    nout++
}

function flush_comments(   i) {
    for (i = 1; i <= ncomment; i++) emit("    " comment[i])
    ncomment = 0
}

# Where a quoted string stands at the end of `text`, starting from `state`
# ("", a single quote or a double one). A backslash escapes outside quotes and inside double
# ones; inside single quotes nothing does.
function quote_state(text, state,   i, c) {
    for (i = 1; i <= length(text); i++) {
        c = substr(text, i, 1)
        if (state == sq) { if (c == sq) state = ""; continue }
        if (c == "\\") { i++; continue }
        if (state == "\"") { if (c == "\"") state = ""; continue }
        if (c == sq || c == "\"") state = c
    }
    return state
}

# A value an ENV or ARG may give. Written into double quotes in a shell, so
# nothing that a shell would treat differently from Docker is let through.
function check_value(name, value, self,   rest, ref) {
    if (value !~ /^[A-Za-z0-9_.\/:${}+,@%=-]*$/)
        fail(name " has a value this translator will not carry into a shell: " value)
    rest = value
    while (match(rest, /[$][{]?[A-Za-z_][A-Za-z0-9_]*[}]?/)) {
        ref = substr(rest, RSTART, RLENGTH)
        gsub(/[${}]/, "", ref)
        if (!self || ref != name)
            fail(name " refers to $" ref "; a value may refer only to the name it sets, and only in ENV")
        rest = substr(rest, RSTART + RLENGTH)
    }
    if (rest ~ /[${}]/) fail(name " has a stray $, { or } in its value: " value)
}

function run_line(text,   continued) {
    continued = (text ~ /\\$/)
    quotes = quote_state(continued ? substr(text, 1, length(text) - 1) : text, quotes)
    if (quotes != "" && continued)
        fail("a line continuation inside a quoted string: Docker removes it and a shell keeps it")
    if (quotes != "" && !continued)
        fail("a RUN ends inside a quoted string")
    return continued
}

function end_run() {
    emit("    )")
    emit("    [ $? -eq 0 ] || exit 1")
}

BEGIN { state = ""; ncomment = 0; nout = 0; gap = 0; quotes = "" }

# Inside an instruction that a backslash continued.
state == "run" {
    if ($0 ~ /^[[:space:]]*#/) fail("a comment line inside a RUN: Docker drops it and a shell does not")
    if ($0 ~ /^[[:space:]]*$/) fail("a blank line inside a RUN")
    emit($0)
    if (!run_line($0)) { end_run(); state = "" }
    next
}
state == "skip" { if ($0 !~ /\\$/) state = ""; next }

/^[[:space:]]*$/ {
    if (marker_open) fail("a @docker-only marker with no instruction directly below it")
    only = 0
    flush_comments()
    emit("")
    next
}

/^# @docker-only/ {
    if ($0 !~ /^# @docker-only: [^[:space:]]/) fail("a @docker-only marker must give its reason")
    if (only) fail("a @docker-only marker inside a marked block")
    # The comments directly above explain the step that is being left out.
    ncomment = 0
    only = 1
    marker_open = 1
    next
}

/^[[:space:]]*#/ {
    if (marker_open) fail("a @docker-only marker with no instruction directly below it")
    if (!only && from != "") comment[++ncomment] = $0
    next
}

{
    marker_open = 0
    if (only) { if ($0 ~ /\\$/) state = "skip"; next }

    if (from == "" && $1 != "FROM") fail("an instruction before FROM: " $1)

    if ($1 == "FROM") {
        if (from != "") fail("a second FROM: one image, one stage")
        if (NF != 2) fail("FROM takes one image here, with no flags and no AS")
        from = $2
        ncomment = 0
        next
    }

    if ($1 == "USER" || $1 == "WORKDIR" || $1 == "ENTRYPOINT" || $1 == "CMD") {
        if ($0 ~ /\\$/) fail($1 " continued over several lines")
        ncomment = 0
        next
    }

    if ($1 == "RUN") {
        body = $0
        sub(/^RUN[[:space:]]+/, "", body)
        if (body ~ /^\[/) fail("RUN in its exec form")
        if (body ~ /^--/) fail("RUN with a flag")
        if (index(body, "<<")) fail("RUN with a here-document")
        if (body == "" || body == "\\") fail("an empty RUN line")
        flush_comments()
        emit("    ( " body)
        quotes = ""
        if (run_line(body)) state = "run"; else end_run()
        next
    }

    if ($1 == "ENV" || $1 == "ARG") {
        if ($0 ~ /\\$/) fail($1 " continued over several lines")
        if ($1 == "ARG" && NF != 2) fail("ARG takes one NAME=default")
        line = "    export"
        for (i = 2; i <= NF; i++) {
            eq = index($i, "=")
            if (eq < 2) fail($1 " needs NAME=value, with a default even if it is empty: " $i)
            name = substr($i, 1, eq - 1)
            value = substr($i, eq + 1)
            if (name !~ /^[A-Za-z_][A-Za-z0-9_]*$/) fail("not a variable name: " name)
            # Read-only or essential in the shell that runs %post.
            if ($1 == "ARG" && name ~ /^(UID|GID|EUID|PPID|HOME|PATH|IFS|PWD|SHELL|USER)$/)
                fail("ARG " name " cannot become a shell variable; it belongs in a @docker-only block")
            check_value(name, value, $1 == "ENV")
            # Docker gives a RUN the ENV value whichever line comes last. An
            # export takes the last.
            if ($1 == "ARG" && (name in envvalue))
                fail("ARG " name " after an ENV of the same name: Docker keeps the ENV value and a shell would not")
            line = line " " name "=\"" value "\""
            if ($1 == "ENV") {
                if (!(name in envvalue)) envorder[++nenv] = name
                envvalue[name] = value
            }
        }
        if (NF < 2) fail($1 " with nothing to set")
        flush_comments()
        emit(line)
        next
    }

    fail("an instruction this translator does not know: " $1 " (mark the step @docker-only, or teach tools/gen-def.sh)")
}

END {
    if (failed) exit 1
    if (state != "") { printf "gen-def: %s: the file ends inside a continued instruction\n", FILENAME > "/dev/stderr"; exit 1 }
    if (marker_open) { printf "gen-def: %s: a @docker-only marker with no instruction below it\n", FILENAME > "/dev/stderr"; exit 1 }
    if (from == "") { printf "gen-def: %s: no FROM\n", FILENAME > "/dev/stderr"; exit 1 }
    if (want == "from") print from
    if (want == "environment")
        for (i = 1; i <= nenv; i++) printf "    export %s=\"%s\"\n", envorder[i], envvalue[envorder[i]]
}
'

# The single quote is handed in: an awk program inside single quotes cannot
# write one, and a hex escape for it is not something every awk knows.
translate() { awk -v want="$1" -v sq="'" "$TRANSLATE" "$DOCKERFILE"; }

# Each part separately, so that a failure stops this script: a command
# substitution inside printf would not.
FROM=$(translate from)
STEPS=$(translate steps)
ENVIRONMENT=$(translate environment)
[ -n "$FROM" ] || die "$DOCKERFILE: no FROM"
[ -n "$STEPS" ] || die "$DOCKERFILE: no steps"

SEEN_FROM=0; SEEN_STEPS=0; SEEN_ENV=0

# Print a stub, or a file a stub names, with its four kinds of line replaced.
expand() {
    local file=$1 depth=$2 line path
    [ -f "$file" ] || die "no such file: $file"
    [ "$depth" -lt 5 ] || die "@file nested too deep at $file"
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            '# @from')        SEEN_FROM=$((SEEN_FROM + 1)); printf 'Bootstrap: docker\nFrom: %s\n' "$FROM" ;;
            '# @steps')       SEEN_STEPS=$((SEEN_STEPS + 1)); printf '%s\n' "$STEPS" ;;
            '# @environment') SEEN_ENV=$((SEEN_ENV + 1)); [ -z "$ENVIRONMENT" ] || printf '%s\n' "$ENVIRONMENT" ;;
            '# @file '*)
                path=${line#\# @file }
                expand "$SRC/$path" $((depth + 1)) ;;
            '# @'*)           die "$file: a line this script does not know: $line" ;;
            *)                printf '%s\n' "$line" ;;
        esac
    done < "$file"
}

OUT=$(mktemp)
trap 'rm -f "$OUT"' EXIT
# Not `expand ... > "$OUT" || die`: a function on the left of || runs with
# -e ignored, the very thing this script exists to keep out of %post.
expand "$STUB" 0 > "$OUT"

[ "$SEEN_FROM" -eq 1 ] || die "$STUB: needs exactly one '# @from' line (found $SEEN_FROM)"
[ "$SEEN_STEPS" -eq 1 ] || die "$STUB: needs exactly one '# @steps' line (found $SEEN_STEPS)"
[ "$SEEN_ENV" -eq 1 ] || die "$STUB: needs exactly one '# @environment' line (found $SEEN_ENV)"

# What Apptainer itself would read differently from what was meant.
#   - a line starting with % opens a section, wherever it is
#   - {{ name }} is a build-argument template from Apptainer 1.2 on
bad=$(grep -n '^%' "$OUT" | grep -v -E '^[0-9]+:%(post|environment|runscript|labels|help|files|setup|test|startscript)([[:space:]]|$)' || true)
[ -z "$bad" ] || die "a line that would open a section of the definition file: $bad"
bad=$(grep -n '{{' "$OUT" || true)
[ -z "$bad" ] || die "'{{' is Apptainer's template syntax: $bad"
for section in post environment runscript; do
    [ "$(grep -c "^%$section\$" "$OUT")" -eq 1 ] || die "the result needs exactly one %$section section"
done

cat "$OUT"
