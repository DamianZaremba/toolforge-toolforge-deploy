#!/bin/bash
# Query the logs of the Toolforge infrastructure in loki-infrastructure.
#
# The network policies of loki-infrastructure allow only Alloy to connect, so
# this script connects through "kubectl port-forward". It works on lima-kilo
# and on the control nodes of tools and toolsbeta.

set -o nounset
set -o errexit
set -o pipefail

NAMESPACE="loki"
TENANT="infrastructure"
KUBECTL=(kubectl --as="${USER:-$(id -un)}" --as-group=system:masters)

help() {
    cat <<EOH
Usage:
    $0 [options] labels
    $0 [options] values LABEL
    $0 [options] query LOGQL

Query the "$TENANT" tenant of loki-infrastructure.

Commands:
    labels
        List the label names.

    values LABEL
        List the values of a label, for example "namespace" or "container".

    query LOGQL
        Print the newest log lines that match a LogQL query, oldest first.
        A metric query prints the JSON result.

Options:
    -h|--help
        Show this help.

    -s|--since DURATION
        How far back to look, for example 10m, 6h or 3d. Defaults to 1h.

    -l|--limit NUMBER
        How many log lines "query" prints at most. Defaults to 100.

Examples:
    $0 values namespace
    $0 --since 6h query '{namespace="jobs-api"} |= "error"'
    $0 query '{namespace="kube-system", container="kube-apiserver"}'
EOH
}

usage_error() {
    echo "$0: ${1?}" >&2
    echo "Run '$0 --help' for the usage." >&2
    exit 1
}

cleanup() {
    if [[ -n "${PORT_FORWARD_PID:-}" ]]; then
        kill "$PORT_FORWARD_PID" 2>/dev/null || :
    fi
    if [[ -n "${PORT_FORWARD_OUTPUT:-}" ]]; then
        rm -f "$PORT_FORWARD_OUTPUT"
    fi
}

# Set LOKI_URL to a local port that is forwarded to the read path of
# loki-infrastructure.
start_port_forward() {
    local service port=""

    if [[ -e /etc/wmcs-project ]] && grep -q -e '^\(tools\|toolsbeta\)$' /etc/wmcs-project; then
        service="loki-infrastructure-read"
    else
        # Local development runs Loki as a single binary, with one service.
        service="loki-infrastructure"
    fi

    PORT_FORWARD_OUTPUT="$(mktemp)"
    # Without a local port, kubectl picks a free one. Thus several users can
    # run this script at the same time on the same node.
    "${KUBECTL[@]}" -n "$NAMESPACE" port-forward "service/$service" :3100 >"$PORT_FORWARD_OUTPUT" 2>&1 &
    PORT_FORWARD_PID=$!

    for _ in $(seq 30); do
        port="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\) .*/\1/p' "$PORT_FORWARD_OUTPUT")"
        if [[ -n "$port" ]]; then
            LOKI_URL="http://127.0.0.1:$port"
            return 0
        fi
        if ! kill -0 "$PORT_FORWARD_PID" 2>/dev/null; then
            break
        fi
        sleep 1
    done
    echo "$0: kubectl port-forward to service/$service did not start:" >&2
    cat "$PORT_FORWARD_OUTPUT" >&2
    exit 1
}

# Send a GET request to the Loki API and print the JSON response. The
# arguments after PATH go to curl, for example the query parameters.
loki_get() {
    local path="${1?}"
    shift
    local response status

    response="$(curl --silent --show-error --get --write-out '\n%{http_code}' \
        --header "X-Scope-OrgID: $TENANT" \
        "$@" \
        "$LOKI_URL/loki/api/v1/$path")"
    status="${response##*$'\n'}"
    response="${response%$'\n'*}"
    if [[ "$status" != "200" ]]; then
        echo "$0: Loki answered with HTTP $status: $response" >&2
        return 1
    fi
    echo "$response"
}

main() {
    local since="1h" limit="100"
    local args=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
        -h | --help)
            help
            exit 0
            ;;
        -s | --since)
            [[ $# -ge 2 ]] || usage_error "$1 needs a value"
            since="$2"
            shift 2
            ;;
        -l | --limit)
            [[ $# -ge 2 ]] || usage_error "$1 needs a value"
            limit="$2"
            shift 2
            ;;
        --)
            shift
            args+=("$@")
            break
            ;;
        -*)
            usage_error "unknown option $1"
            ;;
        *)
            args+=("$1")
            shift
            ;;
        esac
    done

    [[ ${#args[@]} -ge 1 ]] || usage_error "a command is missing"
    case "${args[0]}" in
    labels)
        [[ ${#args[@]} -eq 1 ]] || usage_error "labels takes no arguments"
        ;;
    values)
        [[ ${#args[@]} -eq 2 ]] || usage_error "values takes one label name"
        # The label name is part of the URL path.
        [[ "${args[1]}" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || usage_error "invalid label name ${args[1]}"
        ;;
    query)
        [[ ${#args[@]} -eq 2 ]] || usage_error "query takes one LogQL query, in quotes"
        ;;
    *)
        usage_error "unknown command ${args[0]}"
        ;;
    esac

    trap cleanup EXIT
    start_port_forward

    case "${args[0]}" in
    labels)
        loki_get labels --data-urlencode "since=$since" | jq -r '(.data // [])[]'
        ;;
    values)
        loki_get "label/${args[1]}/values" --data-urlencode "since=$since" | jq -r '(.data // [])[]'
        ;;
    query)
        # Loki returns the newest lines, grouped by stream. Print them
        # oldest first, each with its time (UTC) and namespace/pod/container.
        loki_get query_range \
            --data-urlencode "query=${args[1]}" \
            --data-urlencode "since=$since" \
            --data-urlencode "limit=$limit" |
            jq -r '
                if .data.resultType == "streams" then
                    [.data.result[] | .stream as $stream | .values[] | {time: .[0], stream: $stream, line: .[1]}]
                    | sort_by(.time)[]
                    | "\(.time[0:10] | tonumber | todate) \(.stream.namespace // "-")/\(.stream.pod // "-")/\(.stream.container // "-") \(.line)"
                else
                    .data.result
                end'
        ;;
    esac
}

main "$@"
