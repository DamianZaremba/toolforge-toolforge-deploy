#!/usr/bin/env bats
# bats file_tags=tools,policy,smoke

# Tests for the per-tool pod security policy.
#
# The tests do not depend on the policy engine. Kyverno enforces the policy
# now. Kubernetes ValidatingAdmissionPolicies (VAP) can enforce it later.

set -o nounset

# Kyverno: 'admission webhook "validate.kyverno.svc-fail" denied the request: ...'
# VAP: "ValidatingAdmissionPolicy 'name' with binding 'name' denied request: ..."
POLICY_DENIAL_REGEXP="denied (the )?request"

setup() {
    load "../../global-common"
    _global_setup

    TOOL_UID="$(id -u)"
    BASE_POD_MANIFEST="$BATS_TEST_TMPDIR/compliant-pod.yaml"
    PATCHED_POD_MANIFEST="$BATS_TEST_TMPDIR/patched-pod.yaml"
    _write_compliant_pod_manifest
}

# Run all the policy tests, also when one fails, to see all the policy
# problems in one run.
teardown() {
    _global_teardown_run_all
}

teardown_file() {
    load "../../global-common"
    _global_teardown_file_run_all
}

_write_compliant_pod_manifest() {
    cat >"$BASE_POD_MANIFEST" <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: functional-tests-pod-security-policy
spec:
  hostNetwork: false
  hostIPC: false
  hostPID: false
  restartPolicy: Never
  securityContext:
    runAsUser: $TOOL_UID
    runAsGroup: $TOOL_UID
    fsGroup: $TOOL_UID
    runAsNonRoot: true
    seccompProfile:
      type: RuntimeDefault
  initContainers:
    - name: init
      image: docker-registry.svc.toolforge.org/toolforge-bookworm-sssd:latest
      command: ["/bin/true"]
      workingDir: $HOME
      securityContext: &compliant_container_security_context
        allowPrivilegeEscalation: false
        capabilities:
          drop: ["ALL"]
        privileged: false
        runAsNonRoot: true
        runAsUser: $TOOL_UID
        runAsGroup: $TOOL_UID
        seccompProfile:
          type: RuntimeDefault
  containers:
    - name: main
      image: docker-registry.svc.toolforge.org/toolforge-bookworm-sssd:latest
      command: ["/bin/sh", "-c", "--", "sleep 3600"]
      workingDir: $HOME
      securityContext: *compliant_container_security_context
EOF
}

_write_patched_pod_manifest() {
    local json_patch="${1?}"
    kubectl patch \
        --local \
        --type=json \
        --patch="$json_patch" \
        --filename="$BASE_POD_MANIFEST" \
        --output=yaml \
        >"$PATCHED_POD_MANIFEST"
}

_assert_pod_denied() {
    local json_patch="${1?}"
    _write_patched_pod_manifest "$json_patch"

    run kubectl create --dry-run=server --filename="$PATCHED_POD_MANIFEST"
    assert_failure
    assert_output --regexp "$POLICY_DENIAL_REGEXP"
}

# The API server does not show some fields when they have the default value
# (for example hostNetwork false). The optional fourth argument gives the
# value to use when the field is not shown.
_assert_pod_denied_or_value_enforced() {
    local json_patch="${1?}"
    local field_jsonpath="${2?}"
    local enforced_value_regexp="${3?}"
    local omitted_field_value="${4:-}"
    _write_patched_pod_manifest "$json_patch"

    run --separate-stderr kubectl create \
        --dry-run=server \
        --filename="$PATCHED_POD_MANIFEST" \
        --output="jsonpath={$field_jsonpath}"
    if [[ "$status" -ne 0 ]]; then
        output="$stderr" assert_output --regexp "$POLICY_DENIAL_REGEXP"
        return 0
    fi
    if [[ -z "$output" ]]; then
        output="$omitted_field_value"
    fi
    assert_output --regexp "$enforced_value_regexp"
}

@test "pod policy: accept a compliant pod" {
    run kubectl create --dry-run=server --filename="$BASE_POD_MANIFEST"
    assert_success
}

@test "pod policy: deny pod with pod-level runAsNonRoot false" {
    _assert_pod_denied '[{"op": "replace", "path": "/spec/securityContext/runAsNonRoot", "value": false}]'
}

@test "pod policy: deny pod with supplementalGroups that contain root" {
    _assert_pod_denied '[{"op": "add", "path": "/spec/securityContext/supplementalGroups", "value": [0]}]'
}

@test "pod policy: deny container with runAsUser root" {
    _assert_pod_denied '[{"op": "replace", "path": "/spec/containers/0/securityContext/runAsUser", "value": 0}]'
}

@test "pod policy: deny container with runAsUser of a different user" {
    _assert_pod_denied "[{\"op\": \"replace\", \"path\": \"/spec/containers/0/securityContext/runAsUser\", \"value\": $((TOOL_UID + 1))}]"
}

@test "pod policy: deny container with runAsGroup root" {
    _assert_pod_denied '[{"op": "replace", "path": "/spec/containers/0/securityContext/runAsGroup", "value": 0}]'
}

@test "pod policy: deny container with seccompProfile Unconfined" {
    _assert_pod_denied '[{"op": "replace", "path": "/spec/containers/0/securityContext/seccompProfile/type", "value": "Unconfined"}]'
}

@test "pod policy: deny init container with privileged true" {
    # The API server does not accept privileged true together with
    # allowPrivilegeEscalation false. Thus remove allowPrivilegeEscalation.
    _assert_pod_denied '[
        {"op": "remove", "path": "/spec/initContainers/0/securityContext/allowPrivilegeEscalation"},
        {"op": "replace", "path": "/spec/initContainers/0/securityContext/privileged", "value": true}
    ]'
}

@test "pod policy: deny init container with allowPrivilegeEscalation true" {
    _assert_pod_denied '[{"op": "replace", "path": "/spec/initContainers/0/securityContext/allowPrivilegeEscalation", "value": true}]'
}

@test "pod policy: deny init container with runAsUser root" {
    _assert_pod_denied '[{"op": "replace", "path": "/spec/initContainers/0/securityContext/runAsUser", "value": 0}]'
}

@test "pod policy: deny init container that does not drop all capabilities" {
    _assert_pod_denied '[{"op": "replace", "path": "/spec/initContainers/0/securityContext/capabilities/drop", "value": ["CHOWN"]}]'
}

@test "pod policy: reset hostNetwork true" {
    _assert_pod_denied_or_value_enforced \
        '[{"op": "replace", "path": "/spec/hostNetwork", "value": true}]' \
        '.spec.hostNetwork' \
        '^false$' \
        'false'
}

@test "pod policy: reset hostIPC true" {
    _assert_pod_denied_or_value_enforced \
        '[{"op": "replace", "path": "/spec/hostIPC", "value": true}]' \
        '.spec.hostIPC' \
        '^false$' \
        'false'
}

@test "pod policy: reset hostPID true" {
    _assert_pod_denied_or_value_enforced \
        '[{"op": "replace", "path": "/spec/hostPID", "value": true}]' \
        '.spec.hostPID' \
        '^false$' \
        'false'
}

@test "pod policy: reset pod-level runAsUser root" {
    _assert_pod_denied_or_value_enforced \
        '[{"op": "replace", "path": "/spec/securityContext/runAsUser", "value": 0}]' \
        '.spec.securityContext.runAsUser' \
        "^${TOOL_UID}\$"
}

@test "pod policy: reset pod-level runAsGroup root" {
    _assert_pod_denied_or_value_enforced \
        '[{"op": "replace", "path": "/spec/securityContext/runAsGroup", "value": 0}]' \
        '.spec.securityContext.runAsGroup' \
        "^${TOOL_UID}\$"
}

@test "pod policy: reset pod-level fsGroup root" {
    _assert_pod_denied_or_value_enforced \
        '[{"op": "replace", "path": "/spec/securityContext/fsGroup", "value": 0}]' \
        '.spec.securityContext.fsGroup' \
        "^${TOOL_UID}\$"
}

@test "pod policy: reset pod-level seccompProfile Unconfined" {
    _assert_pod_denied_or_value_enforced \
        '[{"op": "replace", "path": "/spec/securityContext/seccompProfile/type", "value": "Unconfined"}]' \
        '.spec.securityContext.seccompProfile.type' \
        '^RuntimeDefault$'
}

@test "pod policy: reset container privileged true" {
    # The API server does not accept privileged true together with
    # allowPrivilegeEscalation false. Thus remove allowPrivilegeEscalation.
    _assert_pod_denied_or_value_enforced \
        '[
            {"op": "remove", "path": "/spec/containers/0/securityContext/allowPrivilegeEscalation"},
            {"op": "replace", "path": "/spec/containers/0/securityContext/privileged", "value": true}
        ]' \
        '.spec.containers[0].securityContext.privileged' \
        '^false$'
}

@test "pod policy: reset container allowPrivilegeEscalation true" {
    _assert_pod_denied_or_value_enforced \
        '[{"op": "replace", "path": "/spec/containers/0/securityContext/allowPrivilegeEscalation", "value": true}]' \
        '.spec.containers[0].securityContext.allowPrivilegeEscalation' \
        '^false$'
}

@test "pod policy: reset container runAsNonRoot false" {
    _assert_pod_denied_or_value_enforced \
        '[{"op": "replace", "path": "/spec/containers/0/securityContext/runAsNonRoot", "value": false}]' \
        '.spec.containers[0].securityContext.runAsNonRoot' \
        '^true$'
}

@test "pod policy: reset container that does not drop all capabilities" {
    _assert_pod_denied_or_value_enforced \
        '[{"op": "replace", "path": "/spec/containers/0/securityContext/capabilities/drop", "value": ["CHOWN"]}]' \
        '.spec.containers[0].securityContext.capabilities.drop' \
        '^\["ALL"\]$'
}
