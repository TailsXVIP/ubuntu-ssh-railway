# Pterodactyl on a KVM VPS

Pterodactyl Panel needs **systemd** (nginx, php-fpm, MariaDB, redis run as
services). It **cannot** run inside the Railway template container or any
Docker/LXC container without systemd.

## Requirements

- A **KVM VPS** (not a container), Ubuntu 24.04 / Debian 12 / Rocky 9
- Root access
- `panel.example.com` and `node.example.com` pointing to the VPS IP (DNS only,
  not proxied)
- Check first:

```bash
ps -p 1 -o comm=     # must print: systemd
```

## Install

```bash
sudo bash pterodactyl/install-vps.sh
```

The wrapper verifies systemd, refuses to run in a container, then starts the
[official Pterodactyl installer](https://github.com/pterodactyl-installer/pterodactyl-installer).
In its menu choose **0** (panel only) or **2** (panel + wings on the same
machine).

If the script stops with:

```
pterodactyl: systemd is not running as PID 1 ...
```

you are in a container. Move to a KVM VPS and run it there.
