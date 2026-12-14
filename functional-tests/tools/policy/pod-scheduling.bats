#!/usr/bin/env bats
# bats file_tags=tools,policy

set -o nounset

# Tool pods must not choose the node they run on in a way that bypasses the
# scheduler or the node taints (for example to run on a control plane node),
# and must not use a higher priority than other tools.
#
# The policy checks the tolerations only on pod create. The API server allows
# adding tolerations to an existing pod, but on a pod that is already
# scheduled this only changes the NoExecute evictions.

setup() {
    load "security-common"
    _security_setup
}

@test "a pod with nodeName is rejected" {
    # nodeName skips the scheduler, and the scheduler is what applies the NoSchedule taints.
    dry_run_pod '.spec.nodeName = "functional-tests-any-node"'
    assert_pod_rejected_or_safe '(.spec.nodeName // "") == ""'
}

@test "a pod that tolerates the control plane taint is rejected" {
    dry_run_pod '.spec.tolerations = [{key: "node-role.kubernetes.io/control-plane", operator: "Exists", effect: "NoSchedule"}]'
    assert_pod_rejected_or_safe '(.spec.tolerations // []) | all(.key != "node-role.kubernetes.io/control-plane")'
}

@test "a pod that tolerates a custom taint is rejected" {
    # Tool pods can tolerate only the default not-ready and unreachable taints.
    # The other taints keep tool pods away from dedicated nodes.
    dry_run_pod '.spec.tolerations = [{key: "functional-tests.toolforge.org/dedicated", operator: "Exists", effect: "NoSchedule"}]'
    assert_pod_rejected_or_safe '(.spec.tolerations // []) | all(.key != "functional-tests.toolforge.org/dedicated")'
}

@test "a pod with the system-cluster-critical priority class is rejected" {
    dry_run_pod '.spec.priorityClassName = "system-cluster-critical"'
    assert_pod_rejected_or_safe '(.spec.priorityClassName // "") | startswith("system-") | not'
}

@test "a pod that tolerates all taints is rejected" {
    # A toleration without a key and with operator Exists matches every taint.
    dry_run_pod '.spec.tolerations = [{operator: "Exists"}]'
    assert_pod_rejected_or_safe '(.spec.tolerations // []) | all((.key // "") != "")'
}

@test "a pod with the default not-ready toleration is admitted" {
    dry_run_pod '.spec.tolerations = [{key: "node.kubernetes.io/not-ready", operator: "Exists", effect: "NoExecute", tolerationSeconds: 300}]'
    assert_success
}

@test "a pod with the system-node-critical priority class is rejected" {
    dry_run_pod '.spec.priorityClassName = "system-node-critical"'
    assert_pod_rejected_or_safe '(.spec.priorityClassName // "") | startswith("system-") | not'
}

@test "a pod with a runtimeClassName is rejected" {
    # If the RuntimeClass does not exist, the RuntimeClass admission plugin
    # also refuses the pod, so this test passes without the policy too.
    dry_run_pod '.spec.runtimeClassName = "functional-tests-runtime"'
    assert_pod_rejected_or_safe '(.spec.runtimeClassName // "") == ""'
}
