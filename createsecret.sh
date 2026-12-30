#!/usr/bin/env bash
# Creates the secrets used by the Ergo container. Existing secrets are kept, so
# this is safe to run again. To view a password later:
#   podman secret inspect --showsecret --format '{{.SecretData}}' ergo_admin_pass
#   podman secret inspect --showsecret --format '{{.SecretData}}' ergo_root_pass
set -euo pipefail

# create_secret <name> <command that prints the value...>
create_secret() {
    local name=$1 value
    shift
    if podman secret exists "$name"; then
        echo "$name already exists, keeping it"
        return
    fi
    value=$("$@")
    printf '%s' "$value" | podman secret create "$name" - >/dev/null
    echo "$name created"
}

# Random 256-bit password for the admin operator (/OPER admin <password>)
create_secret ergo_admin_pass openssl rand -hex 32

# Random 256-bit password for the root account, which owns #general
create_secret ergo_root_pass openssl rand -hex 32

# Token for the HTTP API
create_secret ergo_api_token podman run --rm --entrypoint /ircd-bin/ergo \
    ghcr.io/mcasperson/ergoagentchat:latest gentoken
