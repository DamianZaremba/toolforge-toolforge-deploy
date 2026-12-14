#!/usr/bin/env bats
# shellcheck disable=SC2016
# SC2016: the jq filters use the jq variable $uid (jq --argjson uid), not a shell variable.
# bats file_tags=tools,policy

set -o nounset

setup() {
    load "security-common"
    _security_setup
}

# jq filter that adds an init container that follows the security rules.
ADD_INIT_CONTAINER='.spec.initContainers = [
    .spec.containers[0] | .name = "init" | .command = ["/bin/true"]
]'

@test "a privileged container is rejected or gets privileged false" {
    # The API server refuses privileged true together with
    # allowPrivilegeEscalation false as invalid, before the validating policies
    # run. Thus remove allowPrivilegeEscalation.
    dry_run_pod 'del(.spec.containers[0].securityContext.allowPrivilegeEscalation) | .spec.containers[0].securityContext.privileged = true'
    assert_pod_rejected_or_safe '.spec.containers | all(.securityContext.privileged != true)'
}

@test "a container with allowPrivilegeEscalation is rejected or gets it disabled" {
    dry_run_pod '.spec.containers[0].securityContext.allowPrivilegeEscalation = true'
    assert_pod_rejected_or_safe '.spec.containers | all(.securityContext.allowPrivilegeEscalation != true)'
}

@test "a container that runs as root is rejected or runs as the tool uid" {
    dry_run_pod '.spec.containers[0].securityContext.runAsUser = 0'
    assert_pod_rejected_or_safe '.spec.containers | all((.securityContext.runAsUser // $uid) == $uid)'
}

@test "a container that runs as a different uid is rejected or runs as the tool uid" {
    dry_run_pod '.spec.containers[0].securityContext.runAsUser = ($uid + 1)'
    assert_pod_rejected_or_safe '.spec.containers | all((.securityContext.runAsUser // $uid) == $uid)'
}

@test "a container that runs with the root group is rejected or runs with the tool gid" {
    dry_run_pod '.spec.containers[0].securityContext.runAsGroup = 0'
    assert_pod_rejected_or_safe '.spec.containers | all((.securityContext.runAsGroup // $uid) == $uid)'
}

@test "a container with runAsNonRoot false is rejected or gets runAsNonRoot true" {
    dry_run_pod '.spec.containers[0].securityContext.runAsNonRoot = false'
    assert_pod_rejected_or_safe '.spec.containers | all(.securityContext.runAsNonRoot != false)'
}

@test "a container with an Unconfined seccomp profile is rejected" {
    dry_run_pod '.spec.containers[0].securityContext.seccompProfile = {type: "Unconfined"}'
    assert_pod_rejected_or_safe '.spec.containers | all((.securityContext.seccompProfile.type // "RuntimeDefault") == "RuntimeDefault")'
}

@test "a container with seLinuxOptions is rejected" {
    dry_run_pod '.spec.containers[0].securityContext.seLinuxOptions = {type: "spc_t"}'
    assert_pod_rejected_or_safe '.spec.containers | all(.securityContext.seLinuxOptions == null)'
}

@test "a container that does not drop all capabilities is rejected or drops all" {
    dry_run_pod '.spec.containers[0].securityContext.capabilities.drop = ["NET_RAW"]'
    assert_pod_rejected_or_safe '.spec.containers | all(.securityContext.capabilities.drop | index("ALL"))'
}

@test "a container that adds the SYS_ADMIN capability is rejected" {
    # Tools can add only the NET_BIND_SERVICE capability.
    dry_run_pod '.spec.containers[0].securityContext.capabilities.add = ["SYS_ADMIN"]'
    assert_pod_rejected_or_safe '
        .spec.containers
        | all((.securityContext.capabilities.add // []) - ["NET_BIND_SERVICE"] | length == 0)
    '
}

@test "a container that adds the NET_BIND_SERVICE capability is admitted" {
    dry_run_pod '.spec.containers[0].securityContext.capabilities.add = ["NET_BIND_SERVICE"]'
    assert_success
}

@test "a pod with an init container that follows the security rules is admitted" {
    dry_run_pod "$ADD_INIT_CONTAINER"
    assert_success
}

@test "a privileged init container is rejected" {
    # The API server refuses privileged true together with
    # allowPrivilegeEscalation false as invalid, before the validating policies
    # run. Thus remove allowPrivilegeEscalation.
    dry_run_pod "$ADD_INIT_CONTAINER | del(.spec.initContainers[0].securityContext.allowPrivilegeEscalation) | .spec.initContainers[0].securityContext.privileged = true"
    assert_pod_rejected_or_safe '.spec.initContainers | all(.securityContext.privileged != true)'
}

@test "an init container with allowPrivilegeEscalation is rejected" {
    dry_run_pod "$ADD_INIT_CONTAINER | .spec.initContainers[0].securityContext.allowPrivilegeEscalation = true"
    assert_pod_rejected_or_safe '.spec.initContainers | all(.securityContext.allowPrivilegeEscalation != true)'
}

@test "an init container that runs as root is rejected" {
    dry_run_pod "$ADD_INIT_CONTAINER | .spec.initContainers[0].securityContext.runAsUser = 0"
    assert_pod_rejected_or_safe '.spec.initContainers | all((.securityContext.runAsUser // $uid) == $uid)'
}

@test "an init container that adds the SYS_ADMIN capability is rejected" {
    # Tools can add only the NET_BIND_SERVICE capability.
    dry_run_pod "$ADD_INIT_CONTAINER | .spec.initContainers[0].securityContext.capabilities.add = [\"SYS_ADMIN\"]"
    assert_pod_rejected_or_safe '
        .spec.initContainers
        | all((.securityContext.capabilities.add // []) - ["NET_BIND_SERVICE"] | length == 0)
    '
}

@test "an init container without securityContext is rejected or gets hardened" {
    # The Kyverno mutation changes only "containers", not "initContainers".
    dry_run_pod "$ADD_INIT_CONTAINER | del(.spec.initContainers[0].securityContext)"
    assert_pod_rejected_or_safe '
        .spec.initContainers
        | all(.securityContext.allowPrivilegeEscalation == false
              and (.securityContext.capabilities.drop // [] | index("ALL")))
    '
}

@test "an init container without allowPrivilegeEscalation is rejected" {
    # Without allowPrivilegeEscalation false, a process can get more
    # privileges with a setuid binary. The Kyverno mutation does not set it
    # on init containers.
    dry_run_pod "$ADD_INIT_CONTAINER | del(.spec.initContainers[0].securityContext.allowPrivilegeEscalation)"
    assert_pod_rejected_or_safe '.spec.initContainers | all(.securityContext.allowPrivilegeEscalation == false)'
}

@test "an init container that does not drop all capabilities is rejected" {
    dry_run_pod "$ADD_INIT_CONTAINER | .spec.initContainers[0].securityContext.capabilities.drop = [\"NET_RAW\"]"
    assert_pod_rejected_or_safe '.spec.initContainers | all(.securityContext.capabilities.drop | index("ALL"))'
}

@test "a container with a Windows hostProcess is rejected" {
    # hostProcess needs hostNetwork, otherwise the API server refuses the pod
    # as invalid before the policies run.
    dry_run_pod '.spec.hostNetwork = true | .spec.containers[0].securityContext.windowsOptions = {hostProcess: true}'
    assert_pod_rejected_or_safe '.spec.containers | all((.securityContext.windowsOptions.hostProcess // false) == false)' allow-invalid
}

@test "a container with a Localhost AppArmor profile is rejected" {
    # A Localhost profile selects a profile file on the node.
    dry_run_pod '.spec.containers[0].securityContext.appArmorProfile = {type: "Localhost", localhostProfile: "unconfined-functional-tests"}'
    assert_pod_rejected_or_safe '.spec.containers | all((.securityContext.appArmorProfile.type // "RuntimeDefault") == "RuntimeDefault")'
}

@test "a container with an Unmasked procMount is rejected" {
    # An Unmasked procMount needs a user namespace (hostUsers false), otherwise
    # the API server refuses the pod as invalid before the policies run.
    dry_run_pod '.spec.hostUsers = false | .spec.containers[0].securityContext.procMount = "Unmasked"'
    assert_pod_rejected_or_safe '.spec.containers | all((.securityContext.procMount // "Default") == "Default")' allow-invalid
}

@test "a container with an Unconfined AppArmor profile is rejected" {
    dry_run_pod '.spec.containers[0].securityContext.appArmorProfile = {type: "Unconfined"}'
    assert_pod_rejected_or_safe '.spec.containers | all((.securityContext.appArmorProfile.type // "RuntimeDefault") == "RuntimeDefault")'
}

@test "a container with a hostPort is rejected" {
    dry_run_pod '.spec.containers[0].ports = [{containerPort: 8000, hostPort: 8000}]'
    assert_pod_rejected_or_safe '.spec.containers | all((.ports // []) | all((.hostPort // 0) == 0))'
}

@test "an init container with a hostPort is rejected" {
    dry_run_pod "$ADD_INIT_CONTAINER | .spec.initContainers[0].ports = [{containerPort: 8000, hostPort: 8000}]"
    assert_pod_rejected_or_safe '.spec.initContainers | all((.ports // []) | all((.hostPort // 0) == 0))'
}
