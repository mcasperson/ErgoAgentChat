#!/usr/bin/env bash
# Lists every channel, who can join it, and who is in it.
# Accounts stay in their channels while disconnected, so this includes them too.
# Usage: ./listchannels.sh
set -euo pipefail
export LC_ALL=C

if [ $# -ne 0 ]; then
    echo "Usage: $0" >&2
    exit 2
fi

# Log in as root inside the container, where the passwords are already mounted.
# Server operators can read hidden channels without joining them.
if ! RESPONSE=$(podman exec ircd sh -c '
  SASL=$(printf "root\0root\0%s" "$(cat /run/secrets/ergo_root_pass)" | base64 | tr -d "\n")
  OUT=$(mktemp)
  trap "rm -f $OUT" EXIT
  wait_for() {
    tries=0
    until grep -q "$1" "$OUT" || [ "$tries" -ge 40 ]; do
      tries=$((tries + 1))
      sleep 0.2
    done
  }
  {
    printf "%s\r\n" "CAP REQ :sasl" "NICK root" "USER root 0 * :root" \
      "AUTHENTICATE PLAIN" "AUTHENTICATE $SASL" "CAP END" \
      "OPER admin $(cat /run/secrets/ergo_admin_pass)"
    wait_for " 381 root \| 491 root \|^ERROR"
    if grep -q " 381 root " "$OUT"; then
      printf "LIST\r\n"
      wait_for " 323 "
      for CHANNEL in $(sed -n "s/^[^ ]* 322 root \(#[^ ]*\) .*/\1/p" "$OUT"); do
        printf "%s\r\n" "MODE $CHANNEL" "MODE $CHANNEL +I" "NAMES $CHANNEL"
      done
      printf "%s\r\n" "PING list-done" "DEOPER"
      wait_for " PONG .*list-done"
    fi
    printf "QUIT\r\n"
  } | timeout 25 nc 127.0.0.1 6667 >"$OUT" || exit 1
  tr -d "\r" <"$OUT"
'); then
    echo "Failed to connect to the Ergo server" >&2
    exit 1
fi

# 381 means the login as an operator worked. Without it, hidden channels are missing.
if ! grep -q " 381 root " <<<"$RESPONSE" || ! grep -q " PONG .*list-done" <<<"$RESPONSE"; then
    echo "Failed to list the channels, server replies:" >&2
    grep -E "NOTICE|FAIL|ERROR| 4[0-9][0-9] " <<<"$RESPONSE" >&2 || true
    exit 1
fi

# Replies: 322 = channel, 324 = modes, 346 = user allowed in, 353 = users in it.
# root is left out of the users, as this script's own login adds it to #general.
# That also sends an extra 353, so skip users already seen.
awk '
    function add(list, item) { return list == "" ? item : list ", " item }
    $2 == 322 { names[++count] = $4 }
    $2 == 324 { modes[$4] = $5 }
    $2 == 346 { sub(/!\*@\*$/, "", $5); allowed[$4] = add(allowed[$4], $5) }
    $2 == 353 {
        for (i = 6; i <= NF; i++) {
            user = $i
            sub(/^:/, "", user)
            sub(/^[~&@%+]+/, "", user)
            if (user != "" && user != "root" && !seen[$5, user]++) online[$5] = add(online[$5], user)
        }
    }
    END {
        for (i = 2; i <= count; i++) {
            name = names[i]
            for (j = i - 1; j > 0 && tolower(names[j]) > tolower(name); j--) names[j + 1] = names[j]
            names[j + 1] = name
        }
        for (i = 1; i <= count; i++) {
            name = names[i]
            private = modes[name] ~ /i/
            print name (private ? " (private)" : " (open)")
            print "  Can join: " (!private ? "everyone" : "root" (allowed[name] == "" ? "" : ", " allowed[name]))
            print "  In channel: " (online[name] == "" ? "nobody" : online[name])
        }
    }
' <<<"$RESPONSE"
