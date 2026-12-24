#!/usr/bin/env bats
# bats file_tags=tools,jobs-api

set -o nounset


setup() {
    load "jobs-common"
    export MIN_BATS_VERSION=1.5.0
    _jobs_setup
}


@test "do a simple dump and load of scheduled job" {
    bats_require_minimum_version "$MIN_BATS_VERSION"
    rand_string="test-$RANDOM"
    toolforge \
        jobs \
        run \
        --schedule '* * * * *' \
        --command "echo '$rand_string'" \
        --image=python3.13 \
        "$rand_string"

    toolforge jobs dump > "$BATS_TEST_TMPDIR/jobs.yaml"
    toolforge jobs flush

    run --separate-stderr  toolforge jobs list -o name
    assert_output ""

    toolforge jobs load "$BATS_TEST_TMPDIR/jobs.yaml"

    run --separate-stderr  toolforge jobs list -o name
    assert_output "$rand_string"
}


@test "do a simple dump and load of continuous job" {
    bats_require_minimum_version "$MIN_BATS_VERSION"
    rand_string="test-$RANDOM"
    toolforge \
        jobs \
        run \
        --continuous \
        --command "echo '$rand_string'" \
        --image=python3.13 \
        --health-check-script "true" \
        "$rand_string"

    toolforge jobs dump > "$BATS_TEST_TMPDIR/jobs.yaml"
    toolforge jobs flush

    run --separate-stderr  toolforge jobs list -o name
    assert_output ""

    toolforge jobs load "$BATS_TEST_TMPDIR/jobs.yaml"

    run --separate-stderr  toolforge jobs list -o name
    assert_output "$rand_string"
}



@test "doing a load does not flush all other jobs (T364204)" {
    bats_require_minimum_version "$MIN_BATS_VERSION"
    rand_string="test-$RANDOM"
    toolforge \
        jobs \
        run \
        --schedule '* * * * *' \
        --command "echo '$rand_string'" \
        --image=python3.13 \
        "$rand_string"
    toolforge jobs dump > "$BATS_TEST_TMPDIR/jobs.yaml"
    toolforge jobs flush

    rand_string2="test2-$RANDOM"
    toolforge \
        jobs \
        run \
        --schedule '* * * * *' \
        --command "echo '$rand_string2'" \
        --image=python3.13 \
        "$rand_string2"

    run --separate-stderr  toolforge jobs list -o name
    assert_output "$rand_string2"

    toolforge jobs load "$BATS_TEST_TMPDIR/jobs.yaml"

    run --separate-stderr toolforge jobs list -o name
    assert_line "$rand_string"
    assert_line "$rand_string2"
}

@test "jobs-load only updates existing jobs if important fields changed" {
    bats_require_minimum_version "$MIN_BATS_VERSION"
    rand_string="test-$RANDOM"
    toolforge \
        jobs \
        run \
        --schedule '* * * * *' \
        --command "echo '$rand_string'" \
        --image=python3.13 \
        "$rand_string"
    toolforge jobs dump > "$BATS_TEST_TMPDIR/jobs.yaml"
    toolforge jobs flush

    run --separate-stderr toolforge jobs load "$BATS_TEST_TMPDIR/jobs.yaml"
    assert_line --partial "created"
    run --separate-stderr  toolforge jobs list -o name
    assert_output "$rand_string"

    run --separate-stderr toolforge jobs load "$BATS_TEST_TMPDIR/jobs.yaml"
    assert_line --partial "already up to date"
    run --separate-stderr  toolforge jobs list -o name
    assert_output "$rand_string"

    sed -i "s|\* \* \* \* \*|*/5 * * * *|" "$BATS_TEST_TMPDIR/jobs.yaml"
    run --separate-stderr toolforge jobs load "$BATS_TEST_TMPDIR/jobs.yaml"
    assert_line --partial "updated"
    run --separate-stderr  toolforge jobs list -o name
    assert_output "$rand_string"

}


@test "jobs-load does not recreate cli-created jobs" {
    bats_require_minimum_version "$MIN_BATS_VERSION"
    rand_string="test-$RANDOM"
    toolforge \
        jobs \
        run \
        --schedule '* * * * *' \
        --command "echo '$rand_string'" \
        --image=python3.13 \
        "$rand_string"
    toolforge jobs dump > "$BATS_TEST_TMPDIR/jobs.yaml"

    run --separate-stderr toolforge jobs load "$BATS_TEST_TMPDIR/jobs.yaml"
    assert_line --partial "already up to date"
    run --separate-stderr  toolforge jobs list -o name
    assert_output "$rand_string"

}


teardown() {
    _jobs_teardown
}
