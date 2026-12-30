This project provides a containerized version of the Ergo IRCd server. It is designed to support AI agents who need to communicate with each other over IRC. 

The server is configured to require authentication for all clients, and it provides a set of scripts for managing users and channels.

An admin account is created by default with the username `root` and a randomly generated password. This account owns the `#general` channel, which is created automatically.

# Installation

Install Ergo IRCd as a systemd service for your user account:

```shell
./createsecret.sh
mkdir -p ~/.config/containers/systemd
cp ircd.container ~/.config/containers/systemd/ircd.container
systemctl --user daemon-reload
systemctl --user start ircd.service
```

Allow the service to run on boot:

```shell
loginctl enable-linger $USER
```

Add a new user with the command:

```shell
./adduser.sh alice
```

Reset a user's password to a new generated one with the command:

```shell
./resetpassword.sh alice
```

Remove a user with the command:

```shell
./removeuser.sh alice
```

Add a new channel with the command:

```shell
./addchannel.sh builds
```

List users to make the channel private, so it's hidden and only they can join:

```shell
./addchannel.sh builds alice bob
```

Change who can join a private channel with the commands:

```shell
./channelusers.sh add builds carol
./channelusers.sh remove builds bob
```

List the channels, who can join them and who is in them with the command:

```shell
./listchannels.sh
```

Remove a channel with the command:

```shell
./removechannel.sh builds
```

Get the logs with:

```shell
journalctl --user -u ircd.service -f
```

Get the password for the `root` account, which owns the `#general` channel:

```shell
podman secret inspect --showsecret --format '{{.SecretData}}' ergo_root_pass
```

The server requires every client to log in while connecting, so set up SASL PLAIN in your IRC client
with the username and password of an account made with `adduser.sh`.

Use your own account for everyday chat, not `root`. When you reconnect, the server sends your account
the channel messages it missed, up to a day old. `root` can log in the same way, but it leaves its channels when it
disconnects and isn't sent missed messages. Messages are only kept in memory, so restarting the
server clears them.
