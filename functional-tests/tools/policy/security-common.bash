# shellcheck disable=SC2154  # bats "run" sets $status, $output and $stderr
# Helpers for the tool pod security tests.
#
# The tests send pods to the API server with "--dry-run=server". This runs all
# the admission controllers (mutating and validating), but does not keep the pod.
#
# A pod that breaks a security rule has two safe results:
# * the API server rejects it (validating policy), or
# * the API server changes it to a safe value (mutating policy).
# The tests accept both, so they work with the Kyverno policies and with the
# native ValidatingAdmissionPolicy/MutatingAdmissionPolicy.

SECURITY_TEST_IMAGE="docker-registry.svc.toolforge.org/toolforge-bookworm-sssd:latest"
SECURITY_TEST_POD_NAME="functional-tests-policy"

# The policy tests do not call _global_teardown. Each test is independent,
# so a failed test does not create the skip file and does not skip the
# tests that come after it.
_security_setup() {
    load "../../global-common"
    _global_setup

    # Do not use TEST_TOOL_UID: it is the name of the test tool user
    # (for example "local.tf-test"), not a numeric uid.
    TOOL_UID="$(id -u)"
    TOOL_NAMESPACE="$(kubectl config view --minify --output 'jsonpath={..namespace}')"
    export TOOL_UID TOOL_NAMESPACE
}

# Print a pod manifest (JSON) that follows all the security rules.
# Give a jq filter as the first argument to change the manifest.
compliant_pod_json() {
    local jq_filter="${1:-.}"
    jq \
        --null-input \
        --argjson uid "$TOOL_UID" \
        --arg name "$SECURITY_TEST_POD_NAME" \
        --arg image "$SECURITY_TEST_IMAGE" \
        '{
            apiVersion: "v1",
            kind: "Pod",
            metadata: {name: $name},
            spec: {
                securityContext: {
                    runAsUser: $uid,
                    runAsGroup: $uid,
                    fsGroup: $uid,
                    runAsNonRoot: true,
                    seccompProfile: {type: "RuntimeDefault"}
                },
                containers: [
                    {
                        name: "main",
                        image: $image,
                        command: ["/bin/sh", "-c", "--", "sleep 3600"],
                        securityContext: {
                            allowPrivilegeEscalation: false,
                            privileged: false,
                            runAsNonRoot: true,
                            capabilities: {drop: ["ALL"]}
                        }
                    }
                ]
            }
        }' \
    | jq --argjson uid "$TOOL_UID" "$jq_filter"
}

# Send a pod to the API server with "--dry-run=server".
# The first argument is a jq filter that changes the compliant pod.
# The result is in $status, $output (the pod as JSON) and $stderr.
dry_run_pod() {
    local jq_filter="${1:-.}"
    local manifest_file="$BATS_TEST_TMPDIR/pod.json"

    compliant_pod_json "$jq_filter" > "$manifest_file"
    echo "Pod manifest:"
    cat "$manifest_file"

    run --separate-stderr kubectl create --dry-run=server --output json --filename "$manifest_file"
    echo "status: $status"
    echo "stderr: $stderr"
}

# Make sure that the last command failed because an admission controller or
# RBAC refused the request. Run the command with "run --separate-stderr".
# Give "allow-invalid" as the first argument to also accept an API validation
# error ("is invalid"). Use it only when the API server itself refuses some
# combinations of fields, before the validating policies run.
assert_request_rejected() {
    local rejection_mode="${1:-}"
    local rejection_regex="(denied|[Ff]orbidden)"
    if [[ "$rejection_mode" == "allow-invalid" ]]; then
        rejection_regex="(denied|[Ff]orbidden|is invalid)"
    fi

    assert_failure
    if [[ "$stderr" =~ "exceeded quota" ]]; then
        fail "request was rejected by the resource quota, not by a policy: $stderr"
    fi
    if ! [[ "$stderr" =~ $rejection_regex ]]; then
        fail "request failed, but not because it was rejected: $stderr"
    fi
}

# Make sure that the pod from dry_run_pod is rejected, or that the admitted
# pod matches the jq condition in the first argument.
# The optional second argument goes to assert_request_rejected.
assert_pod_rejected_or_safe() {
    local safe_condition="${1?}"
    local rejection_mode="${2:-}"

    if [[ "$status" -ne 0 ]]; then
        assert_request_rejected "$rejection_mode"
        return 0
    fi

    echo "Pod was admitted, checking that it is safe: $safe_condition"
    if ! jq --exit-status --argjson uid "$TOOL_UID" "$safe_condition" <<<"$output" >/dev/null; then
        echo "Admitted pod:"
        echo "$output"
        fail "pod was admitted with an unsafe configuration (expected: $safe_condition)"
    fi
}
