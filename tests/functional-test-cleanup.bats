#!/usr/bin/env bats

@test "clean only the previous run's generated files in the tool home" {
    load "../functional-tests/setup_suite"

    local tool_home="$BATS_TEST_TMPDIR/tool home"
    mkdir -p "$tool_home/public_html"
    local generated=(test-12.out test-24.err check-test-9.out check-test-9.err test2-5.out test2-5.err
        test1.out test1.err test-12 test-12.yaml)
    local unrelated=(test-notes.txt test-build.out test-1a.err test-12.out.bak test10.out test1.yaml
        public_html/test-12.out)
    local name
    for name in "${generated[@]}" "${unrelated[@]}"; do
        touch "$tool_home/$name"
    done
    ln -s test-notes.txt "$tool_home/test-99.out"
    mkdir "$tool_home/test-33.out"

    cleanup_test_job_files "$tool_home"

    for name in "${generated[@]}"; do
        [[ ! -e "$tool_home/$name" ]]
    done
    for name in "${unrelated[@]}"; do
        [[ -f "$tool_home/$name" ]]
    done
    [[ -L "$tool_home/test-99.out" ]]
    [[ -d "$tool_home/test-33.out" ]]
}

@test "a repeated job number cannot reuse an earlier test's output" {
    load "../functional-tests/global-common"
    export HOME="$BATS_TEST_TMPDIR"
    echo "earlier run" > "$HOME/test-42.out"
    echo "earlier port check" > "$HOME/check-test-43.out"

    local job
    job=$(unused_filelog_job_name 42)

    [[ $job == test-44 ]]
    grep -Fxq "earlier run" "$HOME/test-42.out"
    grep -Fxq "earlier port check" "$HOME/check-test-43.out"
}
