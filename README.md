# Ubuntu 24.04 SSH on Railway

One-click deploy template: Ubuntu 24.04 container running OpenSSH, reachable over
Railway's TCP proxy.

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/new/template/energetic-playfulness)

Marketplace: https://railway.com/workspace/templates/00145ba5-1f07-4ccc-82d1-47155559de24/marketplace

## Deploy

1. Click **Deploy on Railway** above — it opens
   `railway.com/new/template/energetic-playfulness`.
   (Or **New Project → Deploy from GitHub repo** and pick
   `TailsXVIP/ubuntu-ssh-railway`.)
2. Set the variables (below). If `SSH_PASSWORD` is unset a random one is
   generated at boot and printed in the logs — it never lives in this repo.
3. **Settings → Networking → TCP Proxy** → add port `2222`. Railway shows
   `host:port` for the proxy.
4. Leave the proxy address alone — the container auto-detects Railway's
   `RAILWAY_TCP_PROXY_DOMAIN` + `RAILWAY_TCP_PROXY_PORT`, prints the exact
   `ssh` command and resolves the IPv4 (`SSH IPv4:PORT ...`).
5. Connect:

```bash
ssh -p <TCP_PROXY_PORT> root@<TCP_PROXY_HOST>
# password: the value of SSH_PASSWORD
```

## Variables

| Variable       | Required | Default | Description                                      |
| -------------- | -------- | ------- | ------------------------------------------------ |
| `SSH_PASSWORD` | no       | random  | Password for the SSH user. If unset, a random 24-char password is generated and logged |
| `SSH_USER`     | no       | `root`  | Login user (letters, digits, `. _ -`, max 32). Created if it does not exist |
| `SSH_PORT`     | no       | `2222`  | Port sshd listens on — point the TCP proxy here  |
| `ANTI_DDOS`    | no       | `false` | `true` enables sshd rate limits (`MaxStartups`, `MaxAuthTries 3`, `LoginGraceTime 20`, `MaxSessions 10`) |
| `OS`           | no       | `ubuntu` | Base image: `ubuntu`, `debian`, `rockylinux` or `oraclelinux` |
| `VERSION`      | no       | `24.04` | Release tag for `OS` — Ubuntu: `20.04`, `22.04`, `24.04`, `25.10`; Debian: `12`, `13`; Rocky: `8`, `9`; Oracle: `8`, `9` |
| `WEB_PASSWORD` | no       | –       | Password required to unlock the browser info page (enter it in the page form). Empty = info page disabled |
| `SSH_ADDRESS`  | no       | –       | Optional manual override `HOST:PORT` (hostname or IPv4). Usually left unset — auto-detected |

Every variable is validated at boot. `SSH_ADDRESS` (if you set it) accepts a
hostname (e.g. `sakura.proxy.rlwy.net`) or IPv4 address (four octets, 0-255)
followed by a port from 1 to 65535. Bare `IP` values and out-of-range
octets/ports are rejected. If `SSH_ADDRESS` is unset, Railway's
`RAILWAY_TCP_PROXY_DOMAIN`/`RAILWAY_TCP_PROXY_PORT` are used; with no address
at all the container stops with a clear error. The log prints the exact login
command plus `SSH IPv4:PORT <ipv4>:<port>`.

Generate the password with Railway's secret generator:

```bash
railway variables --set "SSH_USER=root" --set 'SSH_PASSWORD=${{secret(24)}}'
```

Then read it back:

```bash
railway variables --kv | grep SSH_PASSWORD
```

## VPS (without Railway)

Run the installer on a fresh Ubuntu / Debian / Rocky / Oracle VPS as root:

```bash
SSH_USER=root SSH_PASSWORD=«FREEPI_SECRET:SECRET_108» sh vps/install.sh
```

If `SSH_PASSWORD` is omitted it is generated and printed. The script installs
`openssh-server`, configures a drop-in `sshd` config, opens the firewall if
`ufw`/`firewalld` is active, restarts `sshd`, and prints the connect command.
It only touches the host's own `sshd`, so it also works on a VPS that has
Pterodactyl installed (Pterodactyl runs in Docker and is unaffected).

If Pterodactyl **Wings/Node** is detected (`/etc/pterodactyl`, `wings`), the
installer warns, reads the Wings ports from `/etc/pterodactyl/config.yml`
(SFTP 2022, API 8080 and any custom ports), and refuses to reuse one of them
for `SSH_PORT` — ending with a reminder that Wings was left untouched.

The installer backs up `/etc/ssh/sshd_config` to `.bak` once, validates the
result with `sshd -t` before restarting, and warns if your current SSH session
is on a port it is about to change.

It also detects container environments where systemd is not PID 1 (e.g. Docker,
LXC, Railway) and starts `sshd` directly instead of calling `systemctl`, so it
works there too. If the chosen `SSH_PORT` is already in use it stops with a
clear error.

## Pterodactyl (KVM VPS only)

Pterodactyl Panel needs systemd, so it cannot run inside this Railway
container. On a real KVM VPS run:

```bash
sudo bash pterodactyl/install-vps.sh
```

See `pterodactyl/README.md` for requirements and details.

## Testing

`sh tests/validate.sh` runs the entrypoint offline against stubbed system
commands and checks the accepted/rejected variable values and the printed
`ssh` command. No root or Railway account is needed.

## Volume

The service mounts a persistent volume at `/data` (1 GB by default). The info
page reports its real size as `VOLUME DISK: ... (/data)`.

## Notes

- sshd listens on port `2222` (`SSH_PORT` overrides it); point the Railway TCP
  proxy at the same port.
- `PermitRootLogin` is only enabled when `SSH_USER` is `root`.
- This template enables password auth. For anything beyond testing, switch
  `SSH_USER` to a non-root user or add an SSH key.
