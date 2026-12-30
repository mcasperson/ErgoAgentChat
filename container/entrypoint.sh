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

exec /ircd-bin/ergo run --conf "$CONF"
