#!/usr/bin/env bats
# bats file_tags=tools,webservice-cli,smoke

set -o nounset

setup() {
    load "../../global-common"
    _global_setup
}

setup_file() {
    # cleanup just in case
    toolforge webservice stop &>/dev/null || :
    rm -f "service.manifest"
    rm -f "service.template"

    # minimal app for the python webservice, it answers OK to any path
    mkdir -p "$HOME/www/python/src"
    cat >"$HOME/www/python/src/app.py" <<'PYEOF'
def app(environ, start_response):
    start_response('200 OK', [('Content-Type', 'text/plain')])
    return [b'OK']
PYEOF
}

@test "status of stopped webservice" {
    run --separate-stderr toolforge webservice status
    assert_success
    assert_line --partial "webservice is not running"
}

@test "start webservice" {
    run --separate-stderr toolforge webservice python3.13 start
    assert_success
    assert_line --partial "Starting webservice"

    run --separate-stderr toolforge webservice status
    assert_success
    assert_line --partial "webservice of type python3.13 is running"
}

@test "get logs" {
    run --separate-stderr retry "toolforge webservice logs"
    assert_success
    assert_line --partial "/usr/bin/uwsgi"
}

@test "restart" {
    last_line=$(toolforge webservice logs | tail -n 1)
    run --separate-stderr toolforge webservice logs
    assert_success
    assert_line "$last_line"

    run --separate-stderr toolforge webservice restart
    assert_success
    assert_line --partial "Restarting"

    retry "[[ \"\$(toolforge webservice logs | tail -n 1)\" != '$last_line' ]]"

}

@test "can be reached by external url" {
    tool="${USER#*.}"

    case $PROJECT in
    lima-kilo)
        external_url="http://$tool.local:30000"
        ;;
    toolsbeta)
        external_url="https://$tool.beta.toolforge.org"
        ;;
    tools)
        external_url="https://$tool.toolforge.org"
        ;;
    esac

    retry "curl --insecure '$external_url/healthz' | grep '^OK\$'"
}

@test "stop" {
    run --separate-stderr toolforge webservice stop
    assert_success
    assert_line "Stopping webservice"

    run --separate-stderr toolforge webservice status
    assert_success
    assert_line --partial "webservice is not running"
}

@test "shell starts and echoes" {
    random_token="$RANDOM-token"
    run --separate-stderr bash -c "toolforge webservice python3.13 shell -- echo '$random_token'"
    assert_success
    assert_line --partial "$random_token"
}

teardown() {
    _global_teardown
}
