#!/usr/bin/env bash
# Permanently removes a channel, and anyone who is in it. The name can be used again.
# Usage: ./removechannel.sh <channel>   (the leading # is optional)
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
# Ergo treats channel names as case-insensitive and replies in lowercase
CHANNEL="#${NAME,,}"

if [ "$CHANNEL" = "#general" ]; then
    echo "Everyone joins #general when they connect, so it can't be removed" >&2
    exit 2
fi

# Log in as root inside the container, where the passwords are already mounted.
# Ergo only unregisters a channel when given a confirmation code, which it returns
# from the first UNREGISTER. The channel only disappears if it's empty, so make it
# invite-only to stop anyone rejoining, remove its members, then unregister it.
# LIST checks that it has gone. Ergo saves changes in the background, and can write
# the channel back if it's unregistered during a save, so pause between the steps.
if ! RESPONSE=$(podman exec ircd sh -c '
  SASL=$(printf "root\0root\0%s" "$(cat /run/secrets/ergo_root_pass)" | base64 | tr -d "\n")
  OUT=$(mktemp)
  trap "rm -f $OUT" EXIT
  {
    printf "%s\r\n" "CAP REQ :sasl" "NICK root" "USER root 0 * :root" \
      "AUTHENTICATE PLAIN" "AUTHENTICATE $SASL" "CAP END" \
      "OPER admin $(cat /run/secrets/ergo_admin_pass)" \
      "CS UNREGISTER $1"
    sleep 3
    CODE=$(tr -d "\r" <"$OUT" | sed -n "s|.*/CS UNREGISTER $1 \([a-z0-9]*\)$|\1|p")
    if [ -n "$CODE" ]; then
      printf "%s\r\n" "SAMODE $1 +i" "CS CLEAR $1 users"
      sleep 1
      printf "%s\r\n" "CS UNREGISTER $1 $CODE"
      sleep 1
      printf "%s\r\n" "LIST $1"
    fi
    printf "DEOPER\r\n"
    sleep 2
    printf "QUIT\r\n"
  } | timeout 20 nc 127.0.0.1 6667 >"$OUT" || exit 1
  cat "$OUT"
' sh "$CHANNEL"); then
    echo "Failed to connect to the Ergo server" >&2
    exit 1
fi

if grep -q "ChanServ.*Channel $CHANNEL is now unregistered" <<<"$RESPONSE" \
    && grep -q " 323 " <<<"$RESPONSE" && ! grep -qi " 322 root $CHANNEL " <<<"$RESPONSE"; then
    echo "Removed $CHANNEL"
elif grep -q "ChanServ.*No such channel" <<<"$RESPONSE"; then
    echo "$CHANNEL does not exist" >&2
    exit 1
else
    echo "Failed to remove $CHANNEL, server replies:" >&2
    grep -E "NOTICE|FAIL|ERROR| 322 | 4[0-9][0-9] " <<<"$RESPONSE" >&2 || true
    exit 1
fi
