#!/usr/bin/env bats
# bats file_tags=admin,logging

set -o nounset

setup() {
    load "logging-common"
    _logging_setup
}

@test "alloy runs on every node" {
    node_count="$($SUKUBECTL get nodes --no-headers | wc -l)"

    run --separate-stderr retry "[[ \"\$($SUKUBECTL -n alloy get daemonset alloy -o jsonpath='{.status.numberReady}')\" == '$node_count' ]]" 60
    assert_success
}

@test "loki-infrastructure refuses requests without a tenant ID" {
    _start_loki_infrastructure_port_forward

    run --separate-stderr curl --silent --output /dev/null --write-out '%{http_code}' "$LOKI_URL/loki/api/v1/labels"
    assert_success
    assert_output "401"
}

# The label values that the other tests read come from the logs of the last
# hour, so logs from before a deploy can hide for an hour that the deploy
# stopped new logs. This test sends a new log line instead.
@test "loki-infrastructure receives new logs" {
    TEST_POD_NAME="logging-test-$RANDOM"
    marker="loki-infrastructure-test-$RANDOM$RANDOM"
    # Alloy runs on every node, so registry-admission allows its image and
    # each node already has it.
    image="$($SUKUBECTL -n alloy get daemonset alloy -o jsonpath='{.spec.template.spec.containers[?(@.name=="alloy")].image}')"

    $SUKUBECTL -n default run "$TEST_POD_NAME" --image="$image" --restart=Never --command -- /bin/sh -c "echo $marker"
    $SUKUBECTL -n default wait "pod/$TEST_POD_NAME" --for=jsonpath='{.status.phase}'=Succeeded --timeout=120s

    _start_loki_infrastructure_port_forward
    query_command="$(_loki_infrastructure_query_command "{namespace=\"default\", pod=\"$TEST_POD_NAME\"}")"
    run --separate-stderr retry "$query_command | grep --line-regexp --quiet '$marker'" 60
    assert_success
}

@test "loki-infrastructure has logs of toolforge and upstream components" {
    _start_loki_infrastructure_port_forward
    namespaces_command="$(_loki_infrastructure_label_values_command namespace)"

    # Alloy can need some time to send the first logs after a deploy.
    run --separate-stderr retry "$namespaces_command | grep --line-regexp --quiet jobs-api" 60
    assert_success

    run --separate-stderr bash -c "$namespaces_command"
    assert_success
    assert_line "jobs-api"
    assert_line "kube-system"
    assert_line "istio-gateway"
}

@test "loki-infrastructure has logs of static pods" {
    _start_loki_infrastructure_port_forward
    containers_command="$(_loki_infrastructure_label_values_command container)"

    run --separate-stderr retry "$containers_command | grep --line-regexp --quiet kube-apiserver" 60
    assert_success
}

@test "loki-infrastructure has no tool logs" {
    TEST_JOB_NAME="test-$RANDOM"
    marker="loki-tools-test-$RANDOM$RANDOM"

    # Make sure that a tool logged in the last hour, else the check below
    # passes because there are no tool logs to find. Wait until loki-tools has
    # the log line: Alloy reads it for loki-infrastructure at the same time.
    sudo -i -u "$TEST_TOOL_UID" toolforge jobs run "$TEST_JOB_NAME" \
        --image python3.13 \
        --no-filelog \
        --command "echo $marker"
    run --separate-stderr retry "sudo -i -u '$TEST_TOOL_UID' toolforge jobs logs '$TEST_JOB_NAME' | grep --quiet '$marker'" 100
    assert_success

    _start_loki_infrastructure_port_forward
    namespaces_command="$(_loki_infrastructure_label_values_command namespace)"

    run --separate-stderr bash -c "$namespaces_command"
    assert_success
    # Make sure that the list is not empty, else the checks below always pass.
    assert_line "jobs-api"
    refute_line --regexp '^tool-'
    refute_line "image-build"
}

@test "a tool can not connect to loki-infrastructure" {
    TEST_JOB_NAME="test-$RANDOM"
    host="$LOKI_INFRASTRUCTURE_WRITE_SERVICE.loki.svc"
    # getent fails if the name does not resolve. Thus a wrong name does not
    # look like a blocked connection.
    check_command="getent hosts $host && if timeout 5 bash -c 'echo > /dev/tcp/$host/3100' 2>/dev/null; then echo 'loki-infrastructure reachable'; else echo 'loki-infrastructure blocked'; fi"

    sudo -i -u "$TEST_TOOL_UID" toolforge jobs run "$TEST_JOB_NAME" \
        --image python3.13 \
        --no-filelog \
        --wait 120 \
        --command "$check_command"

    run --separate-stderr retry "sudo -i -u '$TEST_TOOL_UID' toolforge jobs logs '$TEST_JOB_NAME' | grep 'loki-infrastructure '" 100
    assert_success
    assert_line --partial "loki-infrastructure blocked"
    refute_line --partial "loki-infrastructure reachable"
}

teardown() {
    _logging_teardown
}
