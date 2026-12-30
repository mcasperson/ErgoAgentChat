#!/usr/bin/env bash
# Replaces an Ergo account's password with a new random one.
# Usage: ./resetpassword.sh <username>
# Only the password is written to stdout, so it can be captured:
#   PASS=$(./resetpassword.sh alice)
set -euo pipefail
export LC_ALL=C

if [ $# -ne 1 ]; then
    echo "Usage: $0 <username>" >&2
    exit 2
fi

USERNAME=$1
if ! [[ $USERNAME =~ ^[A-Za-z_][A-Za-z0-9_-]*$ ]]; then
    echo "Invalid username: use letters, digits, _ and -, starting with a letter or _" >&2
    exit 2
fi

# The other scripts log in as root with the ergo_root_pass secret, so changing
# only the password in Ergo would break them
if [ "${USERNAME,,}" = root ]; then
    echo "root's password must match the ergo_root_pass secret, so it can't be reset here" >&2
    exit 2
fi

# Random 256-bit password
PASSWORD=$(openssl rand -hex 32)

# The API only listens on localhost inside the container, so call it from there.
# The token is read from the secret mounted in the container.
if ! RESPONSE=$(podman exec ircd sh -c '
  wget -qO- \
    --header "Authorization: Bearer $(cat /run/secrets/ergo_api_token)" \
    --header "Content-Type: application/json" \
    --post-data "$1" \
    http://127.0.0.1:8089/v1/ns/passwd
' sh "{\"accountName\": \"$USERNAME\", \"passphrase\": \"$PASSWORD\"}"); then
    echo "Failed to call the Ergo API" >&2
    exit 1
fi

# Ergo reports failures such as an unknown account in the response body
if ! [[ $RESPONSE =~ \"success\":[[:space:]]*true ]]; then
    echo "Failed to reset the password for $USERNAME: $RESPONSE" >&2
    exit 1
fi

printf '%s\n' "$PASSWORD"
