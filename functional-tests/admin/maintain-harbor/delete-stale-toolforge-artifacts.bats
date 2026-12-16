#!/usr/bin/env bats
# bats file_tags=admin,maintain-harbor

set -o nounset

setup() {
    load "maintain-harbor-common"
    _maintain_harbor_setup
    $SUKUBECTL delete jobs --all --grace-period 0 --force 2>/dev/null || :
}

@test "delete stale toolforge artifacts" {
    job_name="test-$RANDOM"
    # shellcheck disable=SC2086
    run --separate-stderr $SUKUBECTL create job "$job_name" --from=cronjob/mh--delete-stale-toolforge-artifacts-cron
    assert_success

    retry "$SUKUBECTL get pods -o name | grep -q \"$job_name\"" 60
    # shellcheck disable=SC2086
    pod=$($SUKUBECTL get pods -o name | grep "$job_name")
    # shellcheck disable=SC2086
    run --separate-stderr retry "$SUKUBECTL logs --follow '$pod'"
    assert_success

    assert_line --regexp "Cleaning up stale artifacts of toolforge project repositories"
    assert_line --regexp "Got .* repositories for project .*"
    assert_line --regexp "Found .* toolforge project repositories with potentially stale artifacts"
    assert_line --regexp "Got a total of [0-9]+ artifacts to delete"

    # The immutable rules are only toggled when there is something to delete
    if [[ "$output" =~ "Got a total of 0 artifacts to delete" ]]; then
        refute_line --regexp "Disabled immutable rule .* for project .*"
    else
        assert_line --regexp "Disabled immutable rule .* for project .*"
        assert_line --regexp "Successfully deleted [0-9]+ stale artifacts of .*"
        assert_line --regexp "Enabled immutable rule .* project .*"
    fi
}

teardown() {
    $SUKUBECTL delete jobs --all --grace-period 0 --force 2>/dev/null || :
    _maintain_harbor_teardown
}
