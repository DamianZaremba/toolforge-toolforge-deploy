#!/usr/bin/env bats
# bats file_tags=admin,logging

set -o nounset

setup() {
    load "logging-common"
    _logging_setup
}

@test "loki-tools has only logs of tool namespaces" {
    TEST_JOB_NAME="test-$RANDOM"
    # Alloy uses the namespace as the tenant.
    tool_tenant="tool-${TEST_TOOL_UID#*.}"

    # Make sure that the list of tenants is not empty, else the check below
    # always passes.
    sudo -i -u "$TEST_TOOL_UID" toolforge jobs run "$TEST_JOB_NAME" \
        --image python3.13 \
        --no-filelog \
        --command "for i in \$(seq 5); do echo 'loki-tools test'; sleep 1; done"
    _wait_for_loki_tools_tenant "$tool_tenant"

    non_tool_tenants="$(grep --invert-match --extended-regexp --line-regexp 'tool-[a-z0-9-]+' <<<"$LOKI_TOOLS_TENANTS" || :)"
    assert_equal "$non_tool_tenants" ""
}

teardown() {
    _logging_teardown
}
