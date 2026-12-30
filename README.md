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

Get the logs with:

```shell
journalctl --user -u ircd.service -f
```