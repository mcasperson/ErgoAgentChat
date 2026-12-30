#!/usr/bin/env bash
# Creates a permanent channel owned by the root account.
# Usage: ./addchannel.sh <channel>   (the leading # is optional)
set -euo pipefail
export LC_ALL=C

if [ $# -ne 1 ]; then
    echo "Usage: $0 <channel>" >&2
    exit 2
fi

NAME=${1#\#}
if ! [[ $NAME =~ ^[A-Za-z0-9_-]{1,63}$ ]]; then
    echo "Invalid channel name: use up to 63 letters, digits, _ and -" >&2
    exit 2
fi
CHANNEL="#$NAME"

# Log in as root inside the container, where the passwords are already mounted.
# Only server operators can create channels, so become one for this session.
if ! RESPONSE=$(podman exec ircd sh -c '
  SASL=$(printf "root\0root\0%s" "$(cat /run/secrets/ergo_root_pass)" | base64 | tr -d "\n")
  {
    printf "%s\r\n" "CAP REQ :sasl" "NICK root" "USER root 0 * :root" \
      "AUTHENTICATE PLAIN" "AUTHENTICATE $SASL" "CAP END" \
      "OPER admin $(cat /run/secrets/ergo_admin_pass)" \
      "JOIN $1" \
      "SAMODE $1 +o root" \
      "CS REGISTER $1" \
      "DEOPER"
    sleep 4
    printf "QUIT\r\n"
  } | timeout 20 nc 127.0.0.1 6667
' sh "$CHANNEL"); then
    echo "Failed to connect to the Ergo server" >&2
    exit 1
fi

if grep -qi "ChanServ.*Channel $CHANNEL successfully registered" <<<"$RESPONSE"; then
    echo "Created $CHANNEL"
elif grep -qi "ChanServ.*already registered" <<<"$RESPONSE"; then
    echo "$CHANNEL already exists" >&2
    exit 1
else
    echo "Failed to create $CHANNEL, server replies:" >&2
    grep -E "NOTICE|FAIL|ERROR| 4[0-9][0-9] " <<<"$RESPONSE" >&2 || true
    exit 1
fi
