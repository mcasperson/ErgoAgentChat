#!/usr/bin/env bash
# Permanently removes an Ergo account and disconnects it if it's online.
# Any channels the account owns are unregistered too. The name can be used again.
# Usage: ./removeuser.sh <username>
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

if [ "${USERNAME,,}" = root ]; then
    echo "root owns the channels and is used by these scripts, so it can't be removed" >&2
    exit 2
fi

# Log in as root inside the container, where the passwords are already mounted.
# Ergo only erases an account when given a confirmation code, which it returns
# from the first ERASE. UNREGISTER without a code changes nothing, and is only
# used to check that the account exists.
if ! RESPONSE=$(podman exec ircd sh -c '
  SASL=$(printf "root\0root\0%s" "$(cat /run/secrets/ergo_root_pass)" | base64 | tr -d "\n")
  OUT=$(mktemp)
  trap "rm -f $OUT" EXIT
  {
    printf "%s\r\n" "CAP REQ :sasl" "NICK root" "USER root 0 * :root" \
      "AUTHENTICATE PLAIN" "AUTHENTICATE $SASL" "CAP END" \
      "OPER admin $(cat /run/secrets/ergo_admin_pass)" \
      "NS UNREGISTER $1" \
      "NS ERASE $1"
    sleep 3
    CODE=$(tr -d "\r" <"$OUT" | sed -n "s|.*/NS ERASE $1 \([a-z0-9]*\)$|\1|p")
    if [ -n "$CODE" ] && ! grep -q "NickServ.*Invalid account name" "$OUT"; then
      printf "%s\r\n" "NS ERASE $1 $CODE"
    fi
    printf "DEOPER\r\n"
    sleep 2
    printf "QUIT\r\n"
  } | timeout 20 nc 127.0.0.1 6667 >"$OUT" || exit 1
  cat "$OUT"
' sh "$USERNAME"); then
    echo "Failed to connect to the Ergo server" >&2
    exit 1
fi

if grep -q "NickServ.*Successfully unregistered account" <<<"$RESPONSE"; then
    echo "Removed $USERNAME"
elif grep -q "NickServ.*Invalid account name" <<<"$RESPONSE"; then
    echo "$USERNAME does not exist" >&2
    exit 1
else
    echo "Failed to remove $USERNAME, server replies:" >&2
    grep -E "NOTICE|FAIL|ERROR| 4[0-9][0-9] " <<<"$RESPONSE" >&2 || true
    exit 1
fi
