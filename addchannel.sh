#!/usr/bin/env bash
# Creates a permanent channel owned by the root account.
# Usage: ./addchannel.sh <channel> [username...]   (the leading # is optional)
# With no usernames, anyone with an account can join the channel. With usernames,
# the channel is private: it's hidden, and only root and those users can join.
set -euo pipefail
export LC_ALL=C

if [ $# -lt 1 ]; then
    echo "Usage: $0 <channel> [username...]" >&2
    exit 2
fi

NAME=${1#\#}
shift
if ! [[ $NAME =~ ^[A-Za-z0-9_-]{1,63}$ ]]; then
    echo "Invalid channel name: use up to 63 letters, digits, _ and -" >&2
    exit 2
fi
CHANNEL="#$NAME"

# Check every user before creating anything
for USERNAME in "$@"; do
    if ! [[ $USERNAME =~ ^[A-Za-z_][A-Za-z0-9_-]*$ ]]; then
        echo "Invalid username: $USERNAME" >&2
        exit 2
    fi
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
# Only server operators can create channels, so become one for this session.
# Nothing is changed if the channel is already registered. A private channel is
# locked before it's registered, so it's never open to others. Users are matched
# by nickname, which Ergo forces to be the same as the account name.
if ! RESPONSE=$(podman exec ircd sh -c '
  CHANNEL=$1
  shift
  SASL=$(printf "root\0root\0%s" "$(cat /run/secrets/ergo_root_pass)" | base64 | tr -d "\n")
  OUT=$(mktemp)
  trap "rm -f $OUT" EXIT
  {
    printf "%s\r\n" "CAP REQ :sasl" "NICK root" "USER root 0 * :root" \
      "AUTHENTICATE PLAIN" "AUTHENTICATE $SASL" "CAP END" \
      "OPER admin $(cat /run/secrets/ergo_admin_pass)" \
      "CS INFO $CHANNEL"
    sleep 3
    if grep -qi "ChanServ.*Channel $CHANNEL is not registered" "$OUT"; then
      printf "%s\r\n" "JOIN $CHANNEL" "SAMODE $CHANNEL +o root"
      if [ $# -gt 0 ]; then
        printf "%s\r\n" "MODE $CHANNEL +is"
        for USERNAME in "$@"; do
          printf "%s\r\n" "MODE $CHANNEL +I $USERNAME!*@*"
        done
      fi
      printf "%s\r\n" "CS REGISTER $CHANNEL" "MODE $CHANNEL" "MODE $CHANNEL +I"
    fi
    printf "DEOPER\r\n"
    sleep 2
    printf "QUIT\r\n"
  } | timeout 20 nc 127.0.0.1 6667 >"$OUT" || exit 1
  tr -d "\r" <"$OUT"
' sh "$CHANNEL" "$@"); then
    echo "Failed to connect to the Ergo server" >&2
    exit 1
fi

fail() {
    echo "$1, server replies:" >&2
    grep -E "NOTICE|FAIL|ERROR| (324|346) | 4[0-9][0-9] " <<<"$RESPONSE" >&2 || true
    exit 1
}

if grep -qi "ChanServ.*Channel $CHANNEL is registered" <<<"$RESPONSE"; then
    echo "$CHANNEL already exists, nothing was changed" >&2
    exit 1
fi
grep -qi "ChanServ.*Channel $CHANNEL successfully registered" <<<"$RESPONSE" \
    || fail "Failed to create $CHANNEL"

if [ $# -eq 0 ]; then
    echo "Created $CHANNEL, open to everyone"
    exit
fi

# Confirm that the channel really is private, and that every user can join
MODES=$(sed -n "s/.* 324 root $CHANNEL +\([A-Za-z]*\).*/\1/Ip" <<<"$RESPONSE")
[[ $MODES == *i* && $MODES == *s* ]] || fail "Created $CHANNEL, but it is NOT private"
for USERNAME in "$@"; do
    grep -qiF " 346 root $CHANNEL $USERNAME!*@*" <<<"$RESPONSE" \
        || fail "Created $CHANNEL, but $USERNAME can't join"
done
echo "Created $CHANNEL, private to: $*"
