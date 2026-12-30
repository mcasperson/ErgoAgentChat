# Random 256-bit admin password. To view it later:
#   podman secret inspect --showsecret --format '{{.SecretData}}' ergo_admin_pass
ADMIN_PASS=$(openssl rand -hex 32) && printf '%s' "$ADMIN_PASS" | podman secret create ergo_admin_pass -
podman run --rm --entrypoint /ircd-bin/ergo ghcr.io/mcasperson/ergoagentchat:latest gentoken | tr -d '\n' | podman secret create ergo_api_token -
