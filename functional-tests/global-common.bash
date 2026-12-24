# Filelog tests keep their output until the next suite run. If a random job
# number repeats, use the next free number so assertions read fresh output.
unused_filelog_job_name() {
    local number=${1:?job number required} path
    while :; do
        for path in "$HOME"/{,check-}test-"$number".{out,err}; do
            if [[ -e $path || -L $path ]]; then
                number=$((number + 1))
                continue 2
            fi
        done
        printf 'test-%s\n' "$number"
        return
    done
}

_global_setup() {
    export BATS_SKIP_FILE="$BATS_TMPDIR/$USER.bats.skip"
    # this allows not running any tests after the first failure
    [[ ! -f "$BATS_SKIP_FILE" ]] || skip "skip remaining tests ($BATS_SKIP_FILE exists)"

    if ! [[ -e /etc/wmcs-project ]]; then
        echo "This tests are meant to run inside a toolforge environment (/etc/wmcs-project not found)"
        exit 1
    fi

    PROJECT="$(cat /etc/wmcs-project)"
    CLUSTER_DOMAIN="$PROJECT.local"
    if [[ "$PROJECT" == "local" ]]; then
        CLUSTER_DOMAIN="cluster.local"
        PROJECT="lima-kilo"
    fi
    export PROJECT
    export CLUSTER_DOMAIN

    bats_load_library 'bats-support'
    bats_load_library 'bats-assert'
}


_global_teardown() {
    if [[ "${BATS_TEST_COMPLETED}" != "1" ]]; then
        echo "Test failed, creating skip file $BATS_SKIP_FILE"
        touch "$BATS_SKIP_FILE"
        return 1
    fi
}

# Use _global_teardown_run_all in teardown() and _global_teardown_file_run_all
# in teardown_file() instead of _global_teardown when all the tests in a file
# must run, also after a test fails. When a test fails, the other tests in the
# file continue. At the end of the file, the next test files are skipped.
_global_teardown_run_all() {
    if [[ "${BATS_TEST_COMPLETED:-}" != "1" ]]; then
        echo "Test failed, the remaining tests in this file continue"
        touch "$BATS_FILE_TMPDIR/test-failed"
        return 1
    fi
}

_global_teardown_file_run_all() {
    if [[ -f "$BATS_FILE_TMPDIR/test-failed" ]]; then
        echo "One or more tests failed, creating skip file $BATS_SKIP_FILE"
        touch "$BATS_SKIP_FILE"
    fi
}

retry() {
    local command="${1?}"
    # default to 120 because:
    # it seems to be enough for toolsbeta speed
    # it may be enough in case the system needs to download a new container image
    local num_tries="${2:-120}"
    echo "Retrying $num_tries times: $command"
    shift
    for _ in $(seq "$num_tries"); do
        bash -c "$command" && return 0
        sleep 1
    done
    return 1
}
