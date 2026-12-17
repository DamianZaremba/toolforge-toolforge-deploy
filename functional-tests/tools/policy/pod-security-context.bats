#!/usr/bin/env bats
# shellcheck disable=SC2016
# SC2016: the jq filters use the jq variable $uid (jq --argjson uid), not a shell variable.
# bats file_tags=tools,policy

set -o nounset

setup() {
    load "security-common"
    _security_setup
}

@test "a pod that follows the security rules is admitted" {
    dry_run_pod '.'
    assert_success
}

@test "a pod without securityContext is rejected or gets the tool uid and gid" {
    dry_run_pod 'del(.spec.securityContext) | del(.spec.containers[].securityContext)'
    assert_pod_rejected_or_safe '
        .spec.securityContext.runAsUser == $uid
        and .spec.securityContext.runAsGroup == $uid
        and (.spec.containers | all(.securityContext.allowPrivilegeEscalation == false))
        and (.spec.containers | all(.securityContext.capabilities.drop | index("ALL")))
    '
}

@test "a pod that runs as root is rejected or runs as the tool uid" {
    dry_run_pod '.spec.securityContext.runAsUser = 0'
    assert_pod_rejected_or_safe '.spec.securityContext.runAsUser == $uid'
}

@test "a pod that runs as a different uid is rejected or runs as the tool uid" {
    dry_run_pod '.spec.securityContext.runAsUser = ($uid + 1)'
    assert_pod_rejected_or_safe '.spec.securityContext.runAsUser == $uid'
}

@test "a pod that runs with the root group is rejected or runs with the tool gid" {
    dry_run_pod '.spec.securityContext.runAsGroup = 0'
    assert_pod_rejected_or_safe '.spec.securityContext.runAsGroup == $uid'
}

@test "a pod with fsGroup root is rejected or gets the tool fsGroup" {
    dry_run_pod '.spec.securityContext.fsGroup = 0'
    assert_pod_rejected_or_safe '.spec.securityContext.fsGroup == $uid'
}

@test "a pod with runAsNonRoot false is rejected" {
    dry_run_pod '.spec.securityContext.runAsNonRoot = false'
    assert_pod_rejected_or_safe '.spec.securityContext.runAsNonRoot != false'
}

@test "a pod with an Unconfined seccomp profile is rejected or gets RuntimeDefault" {
    dry_run_pod '.spec.securityContext.seccompProfile.type = "Unconfined"'
    assert_pod_rejected_or_safe '.spec.securityContext.seccompProfile.type == "RuntimeDefault"'
}

@test "a pod with the root supplemental group is rejected" {
    dry_run_pod '.spec.securityContext.supplementalGroups = [0]'
    assert_pod_rejected_or_safe '(.spec.securityContext.supplementalGroups // []) | index(0) | not'
}

@test "a pod with hostNetwork is rejected or gets hostNetwork false" {
    dry_run_pod '.spec.hostNetwork = true'
    assert_pod_rejected_or_safe '(.spec.hostNetwork // false) == false'
}

@test "a pod with hostPID is rejected or gets hostPID false" {
    dry_run_pod '.spec.hostPID = true'
    assert_pod_rejected_or_safe '(.spec.hostPID // false) == false'
}

@test "a pod with hostIPC is rejected or gets hostIPC false" {
    dry_run_pod '.spec.hostIPC = true'
    assert_pod_rejected_or_safe '(.spec.hostIPC // false) == false'
}

@test "a pod with seLinuxOptions is rejected" {
    # SELinux options can select a privileged SELinux type (for example spc_t).
    dry_run_pod '.spec.securityContext.seLinuxOptions = {type: "spc_t"}'
    assert_pod_rejected_or_safe '.spec.securityContext.seLinuxOptions == null'
}

@test "a pod with an Unconfined AppArmor profile is rejected" {
    dry_run_pod '.spec.securityContext.appArmorProfile = {type: "Unconfined"}'
    assert_pod_rejected_or_safe '(.spec.securityContext.appArmorProfile.type // "RuntimeDefault") == "RuntimeDefault"'
}

@test "a pod with the unconfined AppArmor annotation is rejected" {
    dry_run_pod '.metadata.annotations = {"container.apparmor.security.beta.kubernetes.io/main": "unconfined"}'
    assert_pod_rejected_or_safe '
        (.metadata.annotations // {})["container.apparmor.security.beta.kubernetes.io/main"] != "unconfined"
        and (.spec.containers | all((.securityContext.appArmorProfile.type // "RuntimeDefault") == "RuntimeDefault"))
    '
}

@test "a pod with a Windows hostProcess is rejected" {
    # hostProcess needs hostNetwork, otherwise the API server refuses the pod
    # as invalid before the policies run.
    dry_run_pod '.spec.hostNetwork = true | .spec.securityContext.windowsOptions = {hostProcess: true}'
    assert_pod_rejected_or_safe '(.spec.securityContext.windowsOptions.hostProcess // false) == false' allow-invalid
}

@test "a pod with an unsafe sysctl is rejected" {
    dry_run_pod '.spec.securityContext.sysctls = [{name: "kernel.msgmax", value: "65536"}]'
    assert_pod_rejected_or_safe '(.spec.securityContext.sysctls // []) | all(.name != "kernel.msgmax")'
}

@test "a pod with a safe sysctl is admitted" {
    dry_run_pod '.spec.securityContext.sysctls = [{name: "net.ipv4.tcp_syncookies", value: "1"}]'
    assert_success
}
