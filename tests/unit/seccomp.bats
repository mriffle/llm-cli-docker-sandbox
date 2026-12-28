#!/usr/bin/env bats
# The seccomp profiles a session gets under the Apptainer runtime, read
# without loading them.
#
# They are generated (tools/gen-seccomp.sh, from Docker's default profile at
# a pinned moby tag) and nothing at install or launch time can regenerate
# them, so what is committed is what every session is filtered by. These
# tests hold the committed files to what APPTAINER-PLAN.md's Appendix B says
# they are, and to the copies tools/apptainer-cluster-check.sh carries, so
# that what that script loads on a real machine is what a session gets.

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

@test "seccomp: the profiles are the ones the cluster check carries, and loads on a real machine" {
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

@test "seccomp: the committed profiles are the generator's own, to the byte" {
    # Nothing at install or launch time, and nothing in CI, can regenerate
    # them (the generator fetches Docker's default profile), and the tests
    # below read a few rules of the many: a hand edit of another rule passed
    # them all. A profile changes by running tools/gen-seccomp.sh, which
    # checks every ptrace and ioctl rule for every value of its argument,
    # and its sum here changes with it, in the same commit.
    local name want
    while read -r want name; do
        [ "$(file_sha "$ASSETS/$name")" = "$want" ] \
            || fail_with "$name is not what tools/gen-seccomp.sh last wrote: regenerate it, never edit it; then put its new sum here"
    done <<'SUMS'
03864007b2322b3f5b811005e215800721db611542c698f47dac2181ef559269 seccomp-apptainer-amd64.json
67843bab028eb6a32666c3648aa73b3757bb5fd7a4f53ee4dd1f36fd5554c35c seccomp-apptainer-arm64.json
535fe2358314fe298d2e80f48551b702e3d445b40610d6a1aa0ec703a626ac5b seccomp-apptainer-nested-amd64.json
4d9667efdde78dbf7a4191fe665f98488c8ee3053e61fb733cc04b5a353337a1 seccomp-apptainer-nested-arm64.json
594e2b8701b2e188ac77746c03aa5e49ca1bed652fbb2bc323bfe0e9697f889f seccomp-nested.json
SUMS
}

@test "seccomp: 99 rules for amd64 and 98 for arm64" {
    # Docker's own, resolved, are 41 and 40; ptrace's 22, clone3's one and
    # seccomp's one make 64 and 63; ioctl's 35 make these.
    [ "$(rules "$ASSETS/seccomp-apptainer-amd64.json")" -eq 99 ]
    [ "$(rules "$ASSETS/seccomp-apptainer-arm64.json")" -eq 98 ]
}

@test "seccomp: a session may not ask for a listener on a filter of its own" {
    # Every filter on a process is run and the lowest answer wins. "Ask a
    # listener" is lower than the TRACE that answers clone3, so a filter of
    # the session's own, with a listener that says "carry on", ran the call.
    local f
    for f in "$ASSETS/seccomp-apptainer-amd64.json" "$ASSETS/seccomp-apptainer-arm64.json"; do
        [ "$(rules_for "$f" seccomp)" -eq 1 ] || fail_with "$f names seccomp $(rules_for "$f" seccomp) times"
        # Alone in its rule, and only with SECCOMP_FILTER_FLAG_NEW_LISTENER
        # (8, in the second argument) clear.
        grep -A3 '^    "seccomp"$' "$f" | grep -qF '"args": [{"index": 1, "value": 8, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]' \
            || fail_with "$f allows seccomp with a listener: $(grep -A3 '"seccomp"' "$f" | tr -d '\n')"
        ! grep -q '"seccomp",' "$f" && ! grep -q ', "seccomp"' "$f" || fail_with "$f still allows seccomp outright, among other calls"
    done
    # With nesting asked for, clone3 is allowed outright and there is nothing
    # to get round: seccomp is as Docker has it.
    grep -q '"seccomp"' "$ASSETS/seccomp-apptainer-nested-amd64.json"
}

# A session under Apptainer is on the user's own terminal, and input it put
# there would be run by their shell once it had ended. Docker's profile
# allows ioctl whole, because a container has a terminal of its own.
@test "seccomp: ioctl is allowed for every request but the two that put input into a terminal" {
    local f bit mask want field
    for f in "$ASSETS"/seccomp-apptainer-*.json; do
        # Never outright: the name is alone in each of its rules, and each
        # has a condition on the request, compared as the 32 bits the kernel
        # reads. A plain "not equal" would be passed by 0x100005412.
        [ "$(rules_for "$f" ioctl)" -eq 35 ] || fail_with "$f does not have 35 ioctl rules"
        [ "$(grep -A3 '^    "ioctl"$' "$f" | grep -c '"args": \[{"index": 1, "value": [0-9]*, "valueTwo": [0-9]*, "op": "SCMP_CMP_MASKED_EQ"}]')" -eq 35 ] \
            || fail_with "$f: an ioctl rule is not a masked comparison of the request"
        [ "$(grep -A3 '^    "ioctl"$' "$f" | grep -c '"action": "SCMP_ACT_ALLOW"')" -eq 35 ]
        # TIOCSTI is 0x5412 and TIOCLINUX 0x541c. They differ in bits 1 to 3
        # (mask 14). A request is allowed when any other bit of the 32
        # differs from theirs: set where theirs is clear, clear where set.
        for bit in 0 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31; do
            mask=$((1 << bit))
            if [ $((0x5412 & mask)) -ne 0 ]; then want=0; else want=$mask; fi
            grep -qF "\"args\": [{\"index\": 1, \"value\": $mask, \"valueTwo\": $want, \"op\": \"SCMP_CMP_MASKED_EQ\"}]" "$f" \
                || fail_with "$f: no rule for bit $bit of an ioctl request"
        done
        # Or when bits 1 to 3 are neither's: every value of them but 2 and 12.
        for field in 0 4 6 8 10 14; do
            grep -qF "\"args\": [{\"index\": 1, \"value\": 14, \"valueTwo\": $field, \"op\": \"SCMP_CMP_MASKED_EQ\"}]" "$f" \
                || fail_with "$f: no rule for the value $field of bits 1 to 3"
        done
        for field in 2 12; do
            ! grep -qF "\"value\": 14, \"valueTwo\": $field," "$f" \
                || fail_with "$f allows the request whose bits 1 to 3 are $field"
        done
    done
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

@test "seccomp: ptrace has its 22 rules, and none lets a tracer ask for seccomp events" {
    local f
    for f in "$ASSETS/seccomp-apptainer-amd64.json" "$ASSETS/seccomp-apptainer-arm64.json"; do
        [ "$(rules_for "$f" ptrace)" -eq 22 ] || fail_with "$f does not have 22 ptrace rules"
        # Every one of them is conditional: the name is alone in its rule, and
        # the rule has arguments.
        [ "$(grep -A3 '^    "ptrace"$' "$f" | grep -c '"args": ')" -eq 22 ] \
            || fail_with "$f allows ptrace without a condition"
        # PTRACE_SETOPTIONS (16896), PTRACE_SEIZE (16902) and x86's
        # PTRACE_OLDSETOPTIONS (21), which the kernel takes for the first,
        # only with bit 0x80 of the fourth argument clear.
        local req
        for req in 21 16896 16902; do
            grep -qF "\"args\": [{\"index\": 0, \"value\": $req, \"op\": \"SCMP_CMP_EQ\"}, {\"index\": 3, \"value\": 128, \"valueTwo\": 0, \"op\": \"SCMP_CMP_MASKED_EQ\"}]" "$f" \
                || fail_with "$f: request $req is not held to the seccomp-event bit"
            [ "$(grep -A3 '^    "ptrace"$' "$f" | grep -c "\"value\": $req, \"op\": \"SCMP_CMP_EQ\"")" -eq 1 ] \
                || fail_with "$f: request $req is allowed by a second rule"
        done
        # Below 21 outright; 22 to 0x41ff in twelve blocks, of which the
        # first is 22 and 23; and nothing allows "below 0x4200" any more, which
        # let 21 through with the bit set.
        grep -qF '"args": [{"index": 0, "value": 21, "op": "SCMP_CMP_LT"}]' "$f"
        grep -qF '"args": [{"index": 0, "value": 18446744073709551614, "valueTwo": 22, "op": "SCMP_CMP_MASKED_EQ"}]' "$f"
        [ "$(grep -A3 '^    "ptrace"$' "$f" | grep -c '"index": 0, "value": [0-9]*, "valueTwo": [0-9]*, "op": "SCMP_CMP_MASKED_EQ"')" -eq 12 ]
        ! grep -qF '"value": 16896, "op": "SCMP_CMP_LT"' "$f" || fail_with "$f still allows every request below PTRACE_SETOPTIONS"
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
        # The rule tools/gen-seccomp.sh adds, as it is, last, in the profile
        # Docker is given for --sandbox-apptainer. Here ioctl's rules follow
        # it, so it ends in a comma.
        local want got
        want=$(tail -n 8 "$ASSETS/seccomp-nested.json" | head -n 6)
        got=$(grep -B1 -A4 '^    "chroot", "clone", "clone3", ' "$f" | sed '$s/},$/}/')
        [ -n "$want" ] && [ "$got" = "$want" ] \
            || fail_with "$f does not have the generated namespace rule"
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
