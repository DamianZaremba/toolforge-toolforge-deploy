# shellcheck disable=SC2155
# this file runs once per run
# create a link in each subdirectory so it gets loaded also in case you are running only one file

# Keep the current run's logs for debugging. At the next start, remove only
# job logs (including the envvars suite's test1), port-test probes and job dumps.
cleanup_test_job_files() {
    find -H "${1:?tool home required}" -maxdepth 1 -regextype posix-extended -type f \
        \( -regex '.*/(test|check-test|test2)-[0-9]+\.(out|err)' \
        -o -name 'test1.out' -o -name 'test1.err' \
        -o -regex '.*/test-[0-9]+(\.yaml)?' \) -delete
}

setup_suite() {
    export BATS_SKIP_FILE="$BATS_TMPDIR/$USER.bats.skip"
    # cleanup the skip file on the first run
    rm -f "$BATS_SKIP_FILE"
    export TOOLFORGE_API_URL=$(grep api_gateway -A 2 /etc/toolforge/common.yaml | grep url: | grep -o 'http.*$')
    bats_require_minimum_version 1.5.0

    # Tool accounts are named <project>.<tool>. The admin suite also runs this hook.
    if [[ -s /etc/wmcs-project && $USER == "$(</etc/wmcs-project)."?* ]]; then
        cleanup_test_job_files "${HOME:?}"
    fi
}


teardown_suite() {
    rm -f "$BATS_SKIP_FILE"
}
