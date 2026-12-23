#!/usr/bin/env bats
# The egress proxy and relay of the Apptainer runtime (src/assets/egress-*.js).
#
# The proxy runs on the host's network and parses what the sandboxed agent
# sends it, so its parser and its destination policy are tested as a table,
# in egress-proxy-table.js beside this file. That needs node, which the
# product never asks of a host (the proxy runs with the image's own). A
# machine without node skips these tests and says so; CI sets
# SANDBOX_REQUIRE_NODE=1, which turns the skip into a failure.

load '../helper'

setup() {
    common_setup
    if ! command -v node >/dev/null 2>&1; then
        [ -z "${SANDBOX_REQUIRE_NODE:-}" ] || fail_with "node is required here (SANDBOX_REQUIRE_NODE) and is not on PATH"
        skip "node is not installed"
    fi
}
teardown() { common_teardown; }

table() {
    run node "$REPO_ROOT/tests/unit/egress-proxy-table.js" "$1"
    [ "$status" -eq 0 ] || fail_with "the proxy's $1 table has failures"
    assert_output_contains ' checks, 0 failed'
}

@test "proxy: the request parser takes CONNECT host:port and nothing else" {
    table parser
}

@test "proxy: the destination policy refuses this machine, by every spelling of its addresses" {
    table policy
}

@test "proxy: a tunnel goes to a checked address, and a refusal makes no connection" {
    table live
}

@test "proxy: it listens on a socket only its owner can use, and ends with its lifeline" {
    table socket
}

# The real kernel, not a stand-in for it. Where a network namespace can be
# made (not on macOS, and not where AppArmor restricts them), the proxy is run
# in one against an interface that was never brought up; elsewhere the table
# says in a note what it could not try.
@test "proxy: the kernel is asked which addresses are this machine's, and knows the ones node's list leaves out" {
    table route
}

@test "proxy: neither file needs anything but node itself" {
    local f
    for f in egress-proxy.js egress-relay.js; do
        # Every require() names a module that ships with node.
        ! grep -o "require('[^']*')" "$REPO_ROOT/src/assets/$f" \
            | grep -v -E "require\('(net|dns|dgram|fs|os|path)'\)" \
            || fail_with "$f requires something that is not part of node"
    done
}

@test "proxy: neither file carries anything the image definition or the installer would misread" {
    local f
    for f in egress-proxy.js egress-relay.js; do
        # They are written into the image from a here-document in %post, and
        # that definition is itself embedded in the installers.
        ! grep -n '^%' "$REPO_ROOT/src/assets/$f" || fail_with "$f: a line starting with % would open a section of the definition file"
        ! grep -n '{{' "$REPO_ROOT/src/assets/$f" || fail_with "$f: {{ is Apptainer's template syntax"
        ! grep -n -e '__SANDBOX_ASSET_EOF__' -e '^SANDBOX_FILE_END$' "$REPO_ROOT/src/assets/$f" \
            || fail_with "$f carries a here-document delimiter"
    done
}
