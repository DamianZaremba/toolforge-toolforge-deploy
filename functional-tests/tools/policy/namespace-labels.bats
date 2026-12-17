#!/usr/bin/env bats
# bats file_tags=tools,policy

set -o nounset

# Admission webhooks (for example volume-admission) use the 'tenancy: tool'
# label to select the tool namespaces. A tool that removes or changes this
# label can skip these webhooks. Only RBAC prevents this change, so test it.

setup() {
    load "security-common"
    _security_setup
}

@test "the tool namespace has the tenancy label" {
    # Without this label, volume-admission does not check the pods of the tool.
    run --separate-stderr kubectl get namespace "$TOOL_NAMESPACE" \
        --output "jsonpath={.metadata.labels.tenancy}"
    echo "status: $status"
    echo "stderr: $stderr"
    assert_success
    assert_output "tool"
}

@test "a tool cannot change the tenancy label of its namespace" {
    run --separate-stderr kubectl label namespace "$TOOL_NAMESPACE" \
        "tenancy=functional-tests" --overwrite --dry-run=server
    echo "status: $status"
    echo "stderr: $stderr"
    assert_request_rejected
}

@test "a tool cannot remove the tenancy label of its namespace" {
    run --separate-stderr kubectl label namespace "$TOOL_NAMESPACE" \
        "tenancy-" --dry-run=server
    echo "status: $status"
    echo "stderr: $stderr"
    assert_request_rejected
}
