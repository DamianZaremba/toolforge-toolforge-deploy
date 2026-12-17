#!/usr/bin/env bats
# bats file_tags=tools,policy

set -o nounset

# These tests run real pods and read the capability state of the init container
# process from /proc/self/status.
#
# A tool process runs as a non-root uid, so it has no effective capabilities.
# It can still get the capabilities of its bounding set (CapBnd) when it runs
# a setuid-root binary or a binary with file capabilities. The kernel blocks
# this only when no_new_privs is set (allowPrivilegeEscalation false).
#
# Thus the process can escalate its privileges when:
#   NoNewPrivs is 0, and CapBnd has more than NET_BIND_SERVICE.
#
# The Kyverno mutation does not change init containers. Thus the policy must
# reject an init container that does not set allowPrivilegeEscalation false.

RUNTIME_TEST_POD_NAME="functional-tests-policy-init-runtime"
# Bit 10 is CAP_NET_BIND_SERVICE, the only capability that tools can add.
NET_BIND_SERVICE_CAPABILITY_MASK=$((1 << 10))

setup() {
    load "security-common"
    _security_setup
    kubectl delete pod "$RUNTIME_TEST_POD_NAME" --ignore-not-found --wait=true
}

teardown() {
    kubectl delete pod "$RUNTIME_TEST_POD_NAME" --ignore-not-found --wait=false
}

# Create a pod with an init container that prints its /proc/self/status.
# The first argument is a jq filter that changes the init container.
# The result is in $status, $output and $stderr.
create_runtime_test_pod() {
    local init_container_filter="${1?}"
    local manifest_file="$BATS_TEST_TMPDIR/pod.json"

    compliant_pod_json "
        .metadata.name = \"$RUNTIME_TEST_POD_NAME\"
        | .spec.restartPolicy = \"Never\"
        | .spec.containers[0].command = [\"/bin/true\"]
        | .spec.initContainers = [
            .spec.containers[0]
            | .name = \"init\"
            | .command = [\"/bin/cat\", \"/proc/self/status\"]
            | $init_container_filter
        ]
    " >"$manifest_file"
    echo "Pod manifest:"
    cat "$manifest_file"

    run --separate-stderr kubectl create --filename "$manifest_file"
    echo "status: $status"
    echo "stderr: $stderr"
}

# Make sure that the pod from create_runtime_test_pod was rejected, or that its
# init container process cannot get more capabilities than NET_BIND_SERVICE.
assert_init_container_cannot_escalate() {
    if [[ "$status" -ne 0 ]]; then
        assert_request_rejected
        return 0
    fi

    retry "kubectl logs '$RUNTIME_TEST_POD_NAME' --container=init | grep -q '^NoNewPrivs:'" 120

    local process_status no_new_privs bounding_capabilities_hex
    process_status="$(kubectl logs "$RUNTIME_TEST_POD_NAME" --container=init)"
    echo "Init container capability state:"
    grep -E '^(Uid|Cap[A-Za-z]+|NoNewPrivs):' <<<"$process_status"

    no_new_privs="$(awk '/^NoNewPrivs:/ {print $2}' <<<"$process_status")"
    bounding_capabilities_hex="$(awk '/^CapBnd:/ {print $2}' <<<"$process_status")"

    if [[ "$no_new_privs" == "1" ]]; then
        return 0
    fi

    local extra_bounding_capabilities=$((16#$bounding_capabilities_hex & ~NET_BIND_SERVICE_CAPABILITY_MASK))
    if [[ "$extra_bounding_capabilities" -ne 0 ]]; then
        fail "init container can escalate privileges: NoNewPrivs is $no_new_privs and CapBnd is $bounding_capabilities_hex (more than NET_BIND_SERVICE)"
    fi
}

@test "an init container that adds SYS_ADMIN without allowPrivilegeEscalation cannot escalate" {
    create_runtime_test_pod '.securityContext = {capabilities: {drop: ["ALL"], add: ["SYS_ADMIN"]}}'
    assert_init_container_cannot_escalate
}

@test "an init container without securityContext cannot escalate" {
    create_runtime_test_pod 'del(.securityContext)'
    assert_init_container_cannot_escalate
}

@test "an init container that follows the security rules cannot escalate" {
    # Control test: the compliant init container must start and pass the check.
    create_runtime_test_pod '.'
    assert_success
    assert_init_container_cannot_escalate
}
