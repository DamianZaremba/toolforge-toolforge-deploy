LOKI_LOCAL_PORT=13100

_logging_setup() {
    load "../../global-common"
    _global_setup

    if [[ -z "${TEST_TOOL_UID:-}" ]]; then
        echo "env TEST_TOOL_UID is not set and it's required for this test. The value should be the name of the test tool"
        exit 1
    fi

    SUKUBECTL="kubectl --as=$USER --as-group=system:masters"
    if [[ "$PROJECT" == "lima-kilo" ]]; then
        # Local development runs Loki as a single binary, with one service.
        LOKI_INFRASTRUCTURE_READ_SERVICE="loki-infrastructure"
        LOKI_INFRASTRUCTURE_WRITE_SERVICE="loki-infrastructure"
    else
        LOKI_INFRASTRUCTURE_READ_SERVICE="loki-infrastructure-read"
        LOKI_INFRASTRUCTURE_WRITE_SERVICE="loki-infrastructure-write"
    fi
    # The Loki that is port-forwarded. Only one is at a time.
    LOKI_URL="http://127.0.0.1:$LOKI_LOCAL_PORT"
    export SUKUBECTL LOKI_INFRASTRUCTURE_READ_SERVICE LOKI_INFRASTRUCTURE_WRITE_SERVICE LOKI_URL
}

# Forward the local port to port 3100 of TARGET, a service or a pod in the
# loki namespace. The network policies allow only Alloy to connect, and
# port-forward is not affected by them.
_start_loki_port_forward() {
    local target="${1?}"
    # Close file descriptor 3, else bats waits for the background process.
    $SUKUBECTL -n loki port-forward "$target" "$LOKI_LOCAL_PORT:3100" >/dev/null 2>&1 3>&- &
    PORT_FORWARD_PID=$!
    retry "curl --silent --output /dev/null '$LOKI_URL/ready'" 30
}

_stop_loki_port_forward() {
    if [[ -n "${PORT_FORWARD_PID:-}" ]]; then
        kill "$PORT_FORWARD_PID" 2>/dev/null || :
        # Wait until the port is free for the next port-forward.
        wait "$PORT_FORWARD_PID" 2>/dev/null || :
        PORT_FORWARD_PID=""
    fi
}

# Forward the local port to the read path of loki-infrastructure.
_start_loki_infrastructure_port_forward() {
    _start_loki_port_forward "svc/$LOKI_INFRASTRUCTURE_READ_SERVICE"
}

# Print the values of a label in the "infrastructure" tenant, from the logs of
# the last hour. That is the Loki default, written here to make it visible.
# Streams that an ingester still has in memory can add older values.
_loki_infrastructure_label_values_command() {
    local label="${1?}"
    echo "curl --silent --fail --get --header 'X-Scope-OrgID: infrastructure' '$LOKI_URL/loki/api/v1/label/$label/values' --data-urlencode since=1h | jq -r '.data[]'"
}

# Print the log lines of the last 10 minutes that match QUERY in the
# "infrastructure" tenant.
_loki_infrastructure_query_command() {
    local query="${1?}"
    echo "curl --silent --fail --get --header 'X-Scope-OrgID: infrastructure' '$LOKI_URL/loki/api/v1/query_range' --data-urlencode 'query=$query' --data-urlencode since=10m | jq -r '.data.result[].values[][1]'"
}

# Set LOKI_TOOLS_TENANTS to the tenants that sent logs to loki-tools since its
# pods started, one per line. Loki has no API that lists tenants, so this
# reads the tenant label of a distributor metric. Each pod counts only the
# logs that it received, so this reads every pod that runs a distributor.
_read_loki_tools_tenants() {
    local pod metrics
    LOKI_TOOLS_TENANTS=""
    for pod in $($SUKUBECTL -n loki get pods \
        --selector 'app.kubernetes.io/name=loki-tools,app.kubernetes.io/component in (single-binary,write)' \
        --output name); do
        # The output of retry would fill the output of a failed test.
        _start_loki_port_forward "$pod" >/dev/null
        metrics="$(curl --silent --fail "$LOKI_URL/metrics")"
        _stop_loki_port_forward
        LOKI_TOOLS_TENANTS+="$(sed -n 's/^loki_distributor_bytes_received_total{.*tenant="\([^"]*\)".*/\1/p' <<<"$metrics")"$'\n'
    done
    LOKI_TOOLS_TENANTS="$(sed '/^$/d' <<<"$LOKI_TOOLS_TENANTS" | sort --unique)"
}

# Read the tenants of loki-tools until TENANT is one of them. Alloy can need
# some time to send the first logs of a new pod.
_wait_for_loki_tools_tenant() {
    local tenant="${1?}"
    for _ in $(seq 30); do
        _read_loki_tools_tenants
        if grep --quiet --line-regexp --fixed-strings "$tenant" <<<"$LOKI_TOOLS_TENANTS"; then
            return 0
        fi
        sleep 2
    done
    echo "loki-tools has no logs of $tenant. Its tenants are:"
    echo "$LOKI_TOOLS_TENANTS"
    return 1
}

_logging_teardown() {
    _stop_loki_port_forward
    if [[ -n "${TEST_JOB_NAME:-}" ]]; then
        sudo -i -u "$TEST_TOOL_UID" toolforge jobs delete "$TEST_JOB_NAME" >/dev/null 2>&1 || :
    fi
    if [[ -n "${TEST_POD_NAME:-}" ]]; then
        $SUKUBECTL -n default delete pod "$TEST_POD_NAME" --ignore-not-found --wait=false >/dev/null 2>&1 || :
    fi
    _global_teardown
}
