#!/usr/bin/env bats
# shellcheck disable=SC2016
# SC2016: the jq filters use the jq variable $uid (jq --argjson uid), not a shell variable.
# bats file_tags=tools,policy

set -o nounset

# Ephemeral containers are added to a running pod with "kubectl debug".
# The API server sends this as an UPDATE of the "pods/ephemeralcontainers"
# subresource, not as a pod CREATE.
# The tool RBAC does not permit "pods/ephemeralcontainers" now, thus the API
# server rejects these requests before the policies run. The
# ValidatingAdmissionPolicy also validates this UPDATE, thus the tests also
# pass if the RBAC permits it later. The Kyverno policy does not validate
# ephemeral containers.

EPHEMERAL_TEST_POD_NAME="functional-tests-policy-ephemeral"

setup_file() {
    load "security-common"
    _security_setup

    kubectl delete pod "$EPHEMERAL_TEST_POD_NAME" --ignore-not-found --wait=true
    compliant_pod_json ".metadata.name = \"$EPHEMERAL_TEST_POD_NAME\"" | kubectl create --filename -
    kubectl wait --for=condition=Ready --timeout=120s pod "$EPHEMERAL_TEST_POD_NAME"
}

teardown_file() {
    kubectl delete pod "$EPHEMERAL_TEST_POD_NAME" --ignore-not-found --wait=false
}

setup() {
    load "security-common"
    _security_setup
}

# Add an ephemeral container to the test pod.
# The first argument is a JSON partial container spec for "kubectl debug --custom".
# The remaining arguments go to "kubectl debug".
debug_test_pod() {
    local custom_container_json="${1?}"
    shift
    local custom_file="$BATS_TEST_TMPDIR/ephemeral-container.json"

    echo "$custom_container_json" > "$custom_file"
    run --separate-stderr kubectl debug "$EPHEMERAL_TEST_POD_NAME" \
        --image="$SECURITY_TEST_IMAGE" \
        --container="debugger-$BATS_TEST_NUMBER" \
        --custom="$custom_file" \
        --attach=false \
        "$@" \
        -- /bin/true
    echo "status: $status"
    echo "output: $output"
    echo "stderr: $stderr"
}

# Print the securityContext of the ephemeral container of the current test.
ephemeral_container_security_context() {
    kubectl get pod "$EPHEMERAL_TEST_POD_NAME" --output json \
    | jq --arg name "debugger-$BATS_TEST_NUMBER" \
        '.spec.ephemeralContainers // [] | map(select(.name == $name)) | .[0].securityContext // {}'
}

# Make sure that the ephemeral container is rejected, or that its
# securityContext matches the jq condition in the first argument.
assert_ephemeral_container_rejected_or_safe() {
    local safe_condition="${1?}"

    if [[ "$status" -ne 0 ]]; then
        assert_request_rejected
        return 0
    fi

    local security_context
    security_context="$(ephemeral_container_security_context)"
    echo "Ephemeral container was admitted with securityContext: $security_context"
    if ! jq --exit-status --argjson uid "$TOOL_UID" "$safe_condition" <<<"$security_context" >/dev/null; then
        fail "ephemeral container was admitted with an unsafe configuration (expected: $safe_condition)"
    fi
}

@test "a privileged ephemeral container is rejected (kubectl debug --profile=sysadmin)" {
    debug_test_pod '{}' --profile=sysadmin
    assert_ephemeral_container_rejected_or_safe '.privileged != true'
}

@test "an ephemeral container that runs as root is rejected" {
    debug_test_pod '{"securityContext": {"runAsUser": 0}}' --profile=restricted
    assert_ephemeral_container_rejected_or_safe '(.runAsUser // $uid) == $uid'
}

@test "an ephemeral container with allowPrivilegeEscalation is rejected" {
    debug_test_pod '{"securityContext": {"allowPrivilegeEscalation": true}}' --profile=general
    assert_ephemeral_container_rejected_or_safe '.allowPrivilegeEscalation != true'
}

@test "an ephemeral container that adds the SYS_ADMIN capability is rejected" {
    debug_test_pod '{"securityContext": {"capabilities": {"add": ["SYS_ADMIN"]}}}' --profile=general
    assert_ephemeral_container_rejected_or_safe '(.capabilities.add // []) - ["NET_BIND_SERVICE"] | length == 0'
}
