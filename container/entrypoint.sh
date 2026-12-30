#!/bin/sh
set -eu

CONF="/ircd/ircd.yaml"

if [ ! -f "$CONF" ]; then
    cp /ircd-bin/default.yaml "$CONF"

    # The default languages path is relative, but the files live in /ircd-bin
    sed -i 's|path: languages|path: /ircd-bin/languages|' "$CONF"

    # Generate TLS certs if not mounted
    if [ ! -f /ircd/fullchain.pem ]; then
        /ircd-bin/ergo mkcerts --conf "$CONF"
    fi

    # Set deterministic admin password from Podman secret
    if [ -f /run/secrets/ergo_admin_pass ]; then
        ADMIN_HASH=$(/ircd-bin/ergo genpasswd < /run/secrets/ergo_admin_pass | tail -n1)
        sed -i '/opers:/,/^[^ ]/ s|password:.*|password: "'"$ADMIN_HASH"'"|' "$CONF"
    fi

    # Enable HTTP API on container localhost for programmatic user provisioning
    if [ -f /run/secrets/ergo_api_token ]; then
        API_TOKEN=$(cat /run/secrets/ergo_api_token)
        cat <<EOF >> "$CONF"

api:
  enabled: true
  listener: "127.0.0.1:8089"
  bearer-tokens:
    - "$API_TOKEN"
EOF
    fi
fi

# Disable self-registration, so accounts can only be created by the API or an admin.
# Set on every start rather than in ircd.yaml so it also applies to existing volumes.
export ERGO__ACCOUNTS__REGISTRATION__ENABLED=false

# Require an account to connect, with no exemptions for local addresses
export ERGO__ACCOUNTS__REQUIRE_SASL__ENABLED=true
export ERGO__ACCOUNTS__REQUIRE_SASL__EXEMPTED='[]'
# Clients could otherwise log in by sending PASS account:password instead of SASL
export ERGO__ACCOUNTS__LOGIN_VIA_PASS_COMMAND=false

# Hide IP addresses from other users. With 0 bits everyone gets the same hostname,
# instead of a hash of their IP that shows which users share an address.
export ERGO__SERVER__IP_CLOAKING__ENABLED=true
export ERGO__SERVER__IP_CLOAKING__ENABLED_FOR_ALWAYS_ON=true
export ERGO__SERVER__IP_CLOAKING__NUM_BITS=0

# Hide messages sent before a client joined the channel
export ERGO__HISTORY__RESTRICTIONS__QUERY_CUTOFF=join-time

# Keep accounts in their channels while they're disconnected, so they can read what
# they missed. They're shown as away until they reconnect.
export ERGO__ACCOUNTS__MULTICLIENT__ALWAYS_ON=opt-out
export ERGO__ACCOUNTS__MULTICLIENT__AUTO_AWAY=opt-out

# Nobody can read messages more than a day old. They stay in memory until newer
# messages replace them or the server restarts, but are never saved to disk.
export ERGO__HISTORY__RESTRICTIONS__EXPIRE_TIME=1d
export ERGO__HISTORY__AUTORESIZE_WINDOW=1d

# Stop clients passing data through metadata, or posting under made-up names
export ERGO__METADATA__OPERATOR_ONLY_MODIFICATION=true
export ERGO__SERVER__RELAYMSG__ENABLED=false

# Only server operators can create channels
export ERGO__CHANNELS__OPERATOR_ONLY_CREATION=true

# Join everyone to #general when they connect
export ERGO__CHANNELS__AUTO_JOIN='["#general"]'

# On first start, create the root account and have it register #general, so that
# guests never become the channel's operator.
# Retried on the next start if it fails; never repeated once it succeeds.
setup() {
    tries=0
    until nc -z 127.0.0.1 6667 2>/dev/null; do
        tries=$((tries + 1))
        if [ "$tries" -ge 60 ]; then
            echo "setup: Ergo did not start listening on port 6667" >&2
            return
        fi
        sleep 0.5
    done

    [ -f /ircd/.general-created ] || create_root

    # root is used by the admin scripts, so it must leave when they disconnect,
    # instead of staying in every channel. Set on every start to cover old volumes.
    REPLY=$(api ns/saset '{"accountName": "root", "alwaysOn": "off"}')
    case $REPLY in
        *'"success":true'*) ;;
        *) echo "setup: could not turn off always-on for root: $REPLY" >&2 ;;
    esac

    [ -f /ircd/.general-created ] || create_general
    [ -f /ircd/.autoreplay-enabled ] || enable_autoreplay
}

# api <path> <json>
api() {
    wget -qO- \
        --header "Authorization: Bearer $(cat /run/secrets/ergo_api_token)" \
        --header "Content-Type: application/json" \
        --post-data "$2" \
        "http://127.0.0.1:8089/v1/$1" 2>&1 || true
}

# Connecting requires an account, so root has to be created through the API.
# This reports an error if root already exists, which is fine.
create_root() {
    API_REPLY=$(api ns/saregister \
        "{\"accountName\": \"root\", \"passphrase\": \"$(cat /run/secrets/ergo_root_pass)\"}")
}

create_general() {
    ADMIN_PASS=$(cat /run/secrets/ergo_admin_pass)
    ROOT_PASS=$(cat /run/secrets/ergo_root_pass)

    SASL=$(printf 'root\0root\0%s' "$ROOT_PASS" | base64 | tr -d '\n')
    OUTPUT=$({
        # SAMODE makes root an operator even if someone else joined #general first
        printf '%s\r\n' "CAP REQ :sasl" "NICK root" "USER root 0 * :root" \
            "AUTHENTICATE PLAIN" "AUTHENTICATE $SASL" "CAP END" \
            "OPER admin $ADMIN_PASS" \
            "JOIN #general" \
            "SAMODE #general +o root" \
            "CS REGISTER #general" \
            "DEOPER"
        sleep 5
        printf 'QUIT\r\n'
    } | timeout 20 nc 127.0.0.1 6667) || true

    if echo "$OUTPUT" | grep -qi "ChanServ.*#general successfully registered\|ChanServ.*already registered"; then
        touch /ircd/.general-created
        echo "setup: root account and #general are ready"
    else
        echo "setup: could not create #general, server replies:" >&2
        echo "$API_REPLY" >&2
        echo "$OUTPUT" | grep -E "NOTICE|FAIL|ERROR| 4[0-9][0-9] " >&2 || true
    fi
}

# Send accounts the messages they missed when they reconnect. adduser.sh does this for
# new accounts, so this only covers accounts made before it did. Done once, so users
# can turn it off. Ergo has no server-wide default or API for this setting.
enable_autoreplay() {
    USERS=$(api ns/list '{}' | grep -o '"accountName":"[^"]*"' | cut -d'"' -f4)
    case "
$USERS
" in
        *"
root
"*) ;;
        *) echo "setup: could not list accounts to turn on missed messages" >&2; return ;;
    esac
    USERS=$(echo "$USERS" | grep -vx root || true)

    if [ -n "$USERS" ]; then
        SASL=$(printf 'root\0root\0%s' "$(cat /run/secrets/ergo_root_pass)" | base64 | tr -d '\n')
        OUTPUT=$({
            printf '%s\r\n' "CAP REQ :sasl" "NICK root" "USER root 0 * :root" \
                "AUTHENTICATE PLAIN" "AUTHENTICATE $SASL" "CAP END" \
                "OPER admin $(cat /run/secrets/ergo_admin_pass)"
            echo "$USERS" | while read -r NAME; do
                printf 'NS SASET %s autoreplay-missed on\r\n' "$NAME"
            done
            printf 'DEOPER\r\n'
            sleep 5
            printf 'QUIT\r\n'
        } | timeout 20 nc 127.0.0.1 6667) || true

        CHANGED=$(echo "$OUTPUT" | grep -c "^:NickServ!.*Autoreplay of missed messages is enabled" || true)
        if [ "$CHANGED" -ne "$(echo "$USERS" | wc -l)" ]; then
            echo "setup: could not turn on missed messages for every account, server replies:" >&2
            echo "$OUTPUT" | grep -E "NOTICE|FAIL|ERROR| 4[0-9][0-9] " >&2 || true
            return
        fi
    fi
    touch /ircd/.autoreplay-enabled
    echo "setup: missed messages are sent to accounts when they reconnect"
}

if [ -f /run/secrets/ergo_admin_pass ] && [ -f /run/secrets/ergo_root_pass ] \
    && [ -f /run/secrets/ergo_api_token ]; then
    setup &
fi

exec /ircd-bin/ergo run --conf "$CONF"
