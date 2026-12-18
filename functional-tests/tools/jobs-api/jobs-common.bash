
_jobs_setup() {
    load "../../global-common"
    _global_setup

    toolforge jobs flush
}

_jobs_teardown() {
    _global_teardown
}
