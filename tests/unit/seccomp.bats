#!/usr/bin/env bats
# The seccomp profiles a session gets under the Apptainer runtime, read
# without loading them.
#
# They are generated (tools/gen-seccomp.sh, from Docker's default profile at
# a pinned moby tag) and nothing at install or launch time can regenerate
# them, so what is committed is what every session is filtered by. These
# tests hold the committed files to what APPTAINER-PLAN.md's Appendix B says
# they are, and to the copies tools/apptainer-cluster-check.sh carries: those
# are the ones that have been loaded on real machines.

load '../helper'

setup() { common_setup; }
teardown() { common_teardown; }

ASSETS="$REPO_ROOT/src/assets"

# How many rules a profile has, and how many of them name a system call.
rules() { grep -c '"action": ' "$1"; }
rules_for() { grep -c "\"$2\"" "$1" || true; }

# The profile the cluster check carries under this name, which is one line of
# JSON with no spaces in it.
cluster_check_profile() {
    awk -v name="$1" '
        index($0, "cat > \"$PROFILE_DIR/" name ".json\"") { getline; print; exit }
    ' "$REPO_ROOT/tools/apptainer-cluster-check.sh"
}

@test "seccomp: the session profiles are the ones the cluster check has loaded on real machines" {
    local arch want
    for arch in amd64 arm64; do
        want=$(cluster_check_profile "session-$arch")
        [ -n "$want" ] || fail_with "could not find session-$arch in the cluster check"
        [ "$(tr -d ' \n' < "$ASSETS/seccomp-apptainer-$arch.json")" = "$want" ] \
            || fail_with "seccomp-apptainer-$arch.json is not the profile the cluster check carries"
        want=$(cluster_check_profile "nested-$arch")
        [ -n "$want" ] || fail_with "could not find nested-$arch in the cluster check"
        [ "$(tr -d ' \n' < "$ASSETS/seccomp-apptainer-nested-$arch.json")" = "$want" ] \
            || fail_with "seccomp-apptainer-nested-$arch.json is not the profile the cluster check carries"
    done
}

@test "seccomp: 50 rules for amd64 and 49 for arm64" {
    [ "$(rules "$ASSETS/seccomp-apptainer-amd64.json")" -eq 50 ]
    [ "$(rules "$ASSETS/seccomp-apptainer-arm64.json")" -eq 49 ]
}

@test "seccomp: a profile is a plain OCI document, with nothing of Docker's own in it" {
    local f
    for f in "$ASSETS"/seccomp-apptainer-*.json; do
        assert_file_contains "$f" '"defaultAction": "SCMP_ACT_ERRNO"'
        # Apptainer reads a rule's errno and then overrides it, and does not
        # know Docker's conditions at all: a profile carrying either would
        # load and mean something else.
        refute_file_contains "$f" 'errnoRet'
        refute_file_contains "$f" 'includes'
        refute_file_contains "$f" 'excludes'
        refute_file_contains "$f" 'archMap'
        refute_file_contains "$f" 'minKernel'
        # One architecture a file, named first.
        case "$f" in
            *amd64.json) grep -A1 '"architectures"' "$f" | grep -q '"SCMP_ARCH_X86_64"' ;;
            *arm64.json) grep -A1 '"architectures"' "$f" | grep -q '"SCMP_ARCH_AARCH64"' ;;
        esac
    done
}

@test "seccomp: clone3 is answered by a TRACE rule, and by nothing else" {
    local f
    for f in "$ASSETS/seccomp-apptainer-amd64.json" "$ASSETS/seccomp-apptainer-arm64.json"; do
        # Allowed outright, a session makes a user namespace with it. Denied
        # with EPERM, every thread fails to start, Apptainer's own included.
        [ "$(rules_for "$f" clone3)" -eq 1 ] || fail_with "$f names clone3 other than once"
        grep -A2 '^    "clone3"$' "$f" | grep -q '"action": "SCMP_ACT_TRACE"' \
            || fail_with "$f: clone3 is not under SCMP_ACT_TRACE"
        [ "$(grep -c 'SCMP_ACT_TRACE' "$f")" -eq 1 ] || fail_with "$f traces more than clone3"
    done
}

@test "seccomp: ptrace has its nine rules, and none lets a tracer ask for seccomp events" {
    local f
    for f in "$ASSETS/seccomp-apptainer-amd64.json" "$ASSETS/seccomp-apptainer-arm64.json"; do
        [ "$(rules_for "$f" ptrace)" -eq 9 ] || fail_with "$f does not have nine ptrace rules"
        # Every one of them is conditional: the name is alone in its rule, and
        # the rule has arguments.
        [ "$(grep -A3 '^    "ptrace"$' "$f" | grep -c '"args": ')" -eq 9 ] \
            || fail_with "$f allows ptrace without a condition"
        # PTRACE_SETOPTIONS (16896) and PTRACE_SEIZE (16902) only with bit
        # 0x80 of the fourth argument clear.
        local req
        for req in 16896 16902; do
            grep -qF "\"args\": [{\"index\": 0, \"value\": $req, \"op\": \"SCMP_CMP_EQ\"}, {\"index\": 3, \"value\": 128, \"valueTwo\": 0, \"op\": \"SCMP_CMP_MASKED_EQ\"}]" "$f" \
                || fail_with "$f: request $req is not held to the seccomp-event bit"
            [ "$(grep -c "\"value\": $req, \"op\": \"SCMP_CMP_EQ\"" "$f")" -eq 1 ] \
                || fail_with "$f: request $req is allowed by a second rule"
        done
        grep -qF '"args": [{"index": 0, "value": 16896, "op": "SCMP_CMP_LT"}]' "$f"
        grep -qF '"args": [{"index": 0, "value": 16902, "op": "SCMP_CMP_GT"}]' "$f"
    done
}

@test "seccomp: what Docker keeps from a container without capabilities is not in a session profile" {
    local f call
    for f in "$ASSETS/seccomp-apptainer-amd64.json" "$ASSETS/seccomp-apptainer-arm64.json"; do
        for call in unshare mount umount2 setns pivot_root chroot bpf perf_event_open \
                    keyctl add_key request_key userfaultfd init_module finit_module \
                    kexec_load open_by_handle_at fsopen fsmount move_mount; do
            [ "$(rules_for "$f" "$call")" -eq 0 ] || fail_with "$f allows $call"
        done
        # clone is there, and only with its namespace flags masked.
        [ "$(rules_for "$f" clone)" -eq 1 ]
        grep -A3 '^    "clone"$' "$f" | grep -qF '"args": [{"index": 0, "value": 2114060288, "op": "SCMP_CMP_MASKED_EQ"}]' \
            || fail_with "$f: clone is not held to its namespace-flag mask"
    done
}

@test "seccomp: the nested profiles open the namespace calls and nothing else" {
    local f call
    for f in "$ASSETS/seccomp-apptainer-nested-amd64.json" "$ASSETS/seccomp-apptainer-nested-arm64.json"; do
        # The last rule is the one tools/gen-seccomp.sh adds, as in the
        # profile Docker is given for --sandbox-apptainer.
        [ "$(tail -n 8 "$f")" = "$(tail -n 8 "$ASSETS/seccomp-nested.json")" ] \
            || fail_with "$f does not end in the generated namespace rule"
        refute_file_contains "$f" 'SCMP_ACT_TRACE'
        for call in bpf perf_event_open keyctl add_key userfaultfd init_module kexec_load; do
            [ "$(rules_for "$f" "$call")" -eq 0 ] || fail_with "$f allows $call"
        done
    done
}

@test "seccomp: the profiles carry nothing a here-document would interpret" {
    local f
    for f in "$ASSETS"/seccomp-apptainer-*.json; do
        refute_file_contains "$f" '$'
        refute_file_contains "$f" '`'
        refute_file_contains "$f" '__SANDBOX_ASSET_EOF__'
    done
}
