#!/usr/bin/env bash
# Changes who can join a private channel made with addchannel.sh.
# Usage: ./channelusers.sh add <channel> <username...>
#        ./channelusers.sh remove <channel> <username...>
# Removed users are also kicked out if they're in the channel. The leading # of
# the channel is optional.
set -euo pipefail
export LC_ALL=C

usage() {
    echo "Usage: $0 add|remove <channel> <username...>" >&2
    exit 2
}

[ $# -ge 3 ] || usage
ACTION=$1
[ "$ACTION" = add ] || [ "$ACTION" = remove ] || usage
NAME=${2#\#}
shift 2
if ! [[ $NAME =~ ^[A-Za-z0-9_-]{1,63}$ ]]; then
    echo "Invalid channel name: use up to 63 letters, digits, _ and -" >&2
    exit 2
fi
CHANNEL="#$NAME"

# Check every user before changing anything
for USERNAME in "$@"; do
    if ! [[ $USERNAME =~ ^[A-Za-z_][A-Za-z0-9_-]*$ ]]; then
        echo "Invalid username: $USERNAME" >&2
        exit 2
    fi
    if [ "${USERNAME,,}" = root ]; then
        echo "root owns the channel, so it always has access" >&2
        exit 2
    fi
    # Deleted users can still be removed, as their access outlives the account
    [ "$ACTION" = add ] || continue
    if ! INFO=$(podman exec ircd sh -c '
      wget -qO- \
        --header "Authorization: Bearer $(cat /run/secrets/ergo_api_token)" \
        --header "Content-Type: application/json" \
        --post-data "$1" \
        http://127.0.0.1:8089/v1/ns/info
    ' sh "{\"accountName\": \"$USERNAME\"}"); then
        echo "Failed to call the Ergo API" >&2
        exit 1
    fi
    if ! [[ $INFO =~ \"success\":[[:space:]]*true ]]; then
        echo "User $USERNAME does not exist, create it first with adduser.sh" >&2
        exit 1
    fi
done

# Log in as root inside the container, where the passwords are already mounted.
# Nothing is changed unless the channel is registered and invite-only (+i). Users
# are matched by nickname, which Ergo forces to be the same as the account name.
if ! RESPONSE=$(podman exec ircd sh -c '
  ACTION=$1
  CHANNEL=$2
  shift 2
  SASL=$(printf "root\0root\0%s" "$(cat /run/secrets/ergo_root_pass)" | base64 | tr -d "\n")
  OUT=$(mktemp)
  trap "rm -f $OUT" EXIT
  {
    printf "%s\r\n" "CAP REQ :sasl" "NICK root" "USER root 0 * :root" \
      "AUTHENTICATE PLAIN" "AUTHENTICATE $SASL" "CAP END" \
      "OPER admin $(cat /run/secrets/ergo_admin_pass)" \
      "CS INFO $CHANNEL" "MODE $CHANNEL"
    sleep 3
    if grep -qi "ChanServ.*Channel $CHANNEL is registered" "$OUT" \
        && grep -qi " 324 root $CHANNEL +[a-z]*i" "$OUT"; then
      printf "%s\r\n" "JOIN $CHANNEL"
      for USERNAME in "$@"; do
        if [ "$ACTION" = add ]; then
          printf "%s\r\n" "MODE $CHANNEL +I $USERNAME!*@*"
        else
          printf "%s\r\n" "MODE $CHANNEL -I $USERNAME!*@*" "KICK $CHANNEL $USERNAME"
        fi
      done
      sleep 1
      printf "%s\r\n" "PING check" "MODE $CHANNEL +I" "NAMES $CHANNEL"
    fi
    printf "DEOPER\r\n"
    sleep 2
    printf "QUIT\r\n"
  } | timeout 20 nc 127.0.0.1 6667 >"$OUT" || exit 1
  tr -d "\r" <"$OUT"
' sh "$ACTION" "$CHANNEL" "$@"); then
    echo "Failed to connect to the Ergo server" >&2
    exit 1
fi

fail() {
    echo "$1, server replies:" >&2
    grep -E "NOTICE|FAIL|ERROR| (324|346|353) | 4[0-9][0-9] " <<<"$RESPONSE" >&2 || true
    exit 1
}

if grep -qi "ChanServ.*Channel $CHANNEL is not registered" <<<"$RESPONSE"; then
    echo "$CHANNEL does not exist" >&2
    exit 1
fi
MODES=$(sed -n "s/.* 324 root $CHANNEL +\([A-Za-z]*\).*/\1/Ip" <<<"$RESPONSE" | head -n1)
[ -n "$MODES" ] || fail "Failed to read the settings of $CHANNEL"
if [[ $MODES != *i* ]]; then
    echo "$CHANNEL is open to everyone, so it has no user list. Nothing was changed" >&2
    exit 1
fi

# Check the final state, which is everything after the reply to PING
STATE=$(sed '1,/ PONG .*check/d' <<<"$RESPONSE")
grep -q " 347 " <<<"$STATE" && grep -q " 366 " <<<"$STATE" || fail "Failed to update $CHANNEL"
MEMBERS=$(sed -n 's/.* 353 [^:]*://p' <<<"$STATE" | tr -s ' ' '\n' | sed 's/^[~&@%+]*//')
for USERNAME in "$@"; do
    ALLOWED=no
    ! grep -qiF " 346 root $CHANNEL $USERNAME!*@*" <<<"$STATE" || ALLOWED=yes
    if [ "$ACTION" = add ]; then
        [ $ALLOWED = yes ] || fail "Failed to add $USERNAME to $CHANNEL"
    elif [ $ALLOWED = yes ] || grep -qixF -- "$USERNAME" <<<"$MEMBERS"; then
        fail "Failed to remove $USERNAME from $CHANNEL"
    fi
done

if [ "$ACTION" = add ]; then
    echo "Added to $CHANNEL: $*"
else
    echo "Removed from $CHANNEL: $*"
fi
