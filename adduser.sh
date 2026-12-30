#!/usr/bin/env bash
# Creates an Ergo account with a random password.
# Usage: ./adduser.sh <username>
# Only the password is written to stdout, so it can be captured:
#   PASS=$(./adduser.sh alice)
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

# Random 256-bit password
PASSWORD=$(openssl rand -hex 32)

# The API only listens on localhost inside the container, so call it from there.
# The token is read from the secret mounted in the container.
if ! RESPONSE=$(podman exec ircd sh -c '
  wget -qO- \
    --header "Authorization: Bearer $(cat /run/secrets/ergo_api_token)" \
    --header "Content-Type: application/json" \
    --post-data "$1" \
    http://127.0.0.1:8089/v1/ns/saregister
' sh "{\"accountName\": \"$USERNAME\", \"passphrase\": \"$PASSWORD\"}"); then
    echo "Failed to call the Ergo API" >&2
    exit 1
fi

# Ergo reports failures such as an existing account in the response body
if ! [[ $RESPONSE =~ \"success\":[[:space:]]*true ]]; then
    echo "Failed to create $USERNAME: $RESPONSE" >&2
    exit 1
fi

# Send the user the messages they missed when they reconnect. The API can't change this
# setting, so log in as root inside the container, where the passwords are mounted.
# The account works without it, so a failure here is only a warning.
RESPONSE=$(podman exec ircd sh -c '
  SASL=$(printf "root\0root\0%s" "$(cat /run/secrets/ergo_root_pass)" | base64 | tr -d "\n")
  {
    printf "%s\r\n" "CAP REQ :sasl" "NICK root" "USER root 0 * :root" \
      "AUTHENTICATE PLAIN" "AUTHENTICATE $SASL" "CAP END" \
      "OPER admin $(cat /run/secrets/ergo_admin_pass)" \
      "NS SASET $1 autoreplay-missed on" "DEOPER"
    sleep 2
    printf "QUIT\r\n"
  } | timeout 20 nc 127.0.0.1 6667
' sh "$USERNAME") || true
if ! grep -q "^:NickServ!.*Autoreplay of missed messages is enabled" <<<"$RESPONSE"; then
    echo "Warning: created $USERNAME, but it won't be sent missed messages when it reconnects" >&2
fi

printf '%s\n' "$PASSWORD"
