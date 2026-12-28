# Ubuntu SSH on Railway

A Linux server you can SSH into, deployed on Railway in one click. It runs
Ubuntu 24.04 by default (Debian, Rocky Linux and Oracle Linux also work) and
includes a password-protected web page with your connection details and live
system stats.

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/new/template/energetic-playfulness)

![Dashboard showing the SSH address, the connect command and live CPU, network, RAM and disk stats](docs/dashboard.png)

[Railway marketplace page](https://railway.com/workspace/templates/00145ba5-1f07-4ccc-82d1-47155559de24/marketplace)

## Quick start

1. Click **Deploy on Railway** above. Or choose **New Project → Deploy from
   GitHub repo** and pick `TailsXVIP/ubuntu-ssh-railway`.
2. Set `SSH_PASSWORD`, and `WEB_PASSWORD` if you want the web page. Without
   `SSH_PASSWORD`, a random password is created at each start and printed in
   the deploy logs.
3. If the service has no TCP proxy yet, add one under **Settings → Networking →
   TCP Proxy** with port `2222`.
4. Copy the `connect with: ssh ...` command from the deploy logs, or fill in the
   proxy address yourself:

```bash
ssh -p <TCP_PROXY_PORT> root@<TCP_PROXY_HOST>
```

The container finds the proxy address by itself. It stops with an error if
there is no TCP proxy and `IP_PORT` is not set.

## Web dashboard

Set `WEB_PASSWORD`, add a public domain to the service, open it and enter that
password.

| Login | Phone, dark mode |
| ----- | ---------------- |
| <img src="docs/login.png" alt="Login page with a web password field" width="560"> | <img src="docs/mobile.png" alt="Dashboard on a phone in dark mode" width="220"> |

- SSH address, connect command and connection details, each with a copy button
- Ready-to-copy commands to upload and download files, open SFTP and forward a port
- Gauges for CPU, memory, disk and volume, which turn amber at 75% and red at 90%
- CPU and network charts for the last 3 minutes, updated every 3 seconds
- Five styles to pick from in the header: your distro's colours (Ubuntu, Debian,
  Rocky or Oracle), Terminal, Glass, Minimal and Snow
- Light and dark mode, following your device until you switch it yourself.
  Terminal is always dark
- Falling snow you can switch on or off with the snowflake button (on by
  default only in the Snow style)
- The browser remembers your choices

The page is off when `WEB_PASSWORD` is empty. If the domain does not load, check
that it points at the port in the `info page served on port ...` log line.

## Variables

Everything is optional when a Railway TCP proxy is attached. The container stops
with a clear message in the logs if an SSH value is invalid.

### SSH

| Variable       | Default | Description |
| -------------- | ------- | ----------- |
| `SSH_PASSWORD` | random  | Password for the SSH user |
| `SSH_USER`     | `root`  | Login user, created if missing. Letters, digits, `.`, `_`, `-`; max 32 |
| `SSH_PORT`     | `2222`  | Port sshd listens on. The TCP proxy must point to the same port |
| `ANTI_DDOS`    | `false` | `true` limits login attempts and connections (`MaxStartups 10:30:60`, `MaxAuthTries 3`, `LoginGraceTime 20`, `MaxSessions 10`) |
| `IP_PORT`      | auto    | Public address as `HOST:PORT`, with a hostname or IPv4. Overrides the detected proxy |
| `SSH_ADDRESS`  | –       | Older name for `IP_PORT`; ignored when `IP_PORT` is set |

### Web dashboard

| Variable        | Default | Description |
| --------------- | ------- | ----------- |
| `WEB_PASSWORD`  | –       | Password for the web page. Empty turns the page off |
| `SSH_INFO_PORT` | auto    | Port for the web page; must differ from `SSH_PORT`. Defaults to Railway's `PORT`, or to `8080` if the service has a public domain and `PORT` is unset or equal to `SSH_PORT` |

### Image (used at build time)

| Variable  | Default  | Description |
| --------- | -------- | ----------- |
| `OS`      | `ubuntu` | `ubuntu`, `debian`, `rockylinux` or `oraclelinux` |
| `VERSION` | `24.04`  | Image tag. Ubuntu: `20.04`, `22.04`, `24.04`, `25.10`. Debian: `12`, `13`. Rocky and Oracle: `8`, `9` |

Set both when you change `OS`, for example `OS=debian` and `VERSION=12`.

### Advanced

| Variable            | Default | Description |
| ------------------- | ------- | ----------- |
| `RAILWAY_API_TOKEN` | –       | Lets the container save the detected IPv4 address and port to `IP_PORT`. Not needed for normal use |

### Set a password from the Railway CLI

```bash
railway variables --set "SSH_USER=root" --set 'SSH_PASSWORD=${{secret(24)}}'
```

Read it back:

```bash
railway variables --kv | grep SSH_PASSWORD
```

## Good to know

- **Only the volume is kept.** The template mounts one at `/data`. Files
  elsewhere are lost on redeploy, so save your work there.
- **SSH may warn that the host key changed.** A rebuilt container can have new
  host keys. After a redeploy you made yourself, clear the old key:

  ```bash
  ssh-keygen -R "[<TCP_PROXY_HOST>]:<TCP_PROXY_PORT>"
  ```

- **Password login is on.** Use long, different values for `SSH_PASSWORD` and
  `WEB_PASSWORD`. For more than testing, use a non-root `SSH_USER`, which also
  turns off root login over SSH, or add an SSH key.

## Use it on your own VPS

The installer sets up SSH on Ubuntu, Debian, Rocky or Oracle Linux without
Railway. Run these as root:

```bash
git clone https://github.com/TailsXVIP/ubuntu-ssh-railway.git
cd ubuntu-ssh-railway
SSH_USER=root SSH_PASSWORD='choose-a-long-password' sh vps/install.sh
```

If you leave out `SSH_PASSWORD`, one is generated and printed. `SSH_PORT`
defaults to `22` here. The installer:

- installs `openssh-server` and opens the port in `ufw` or `firewalld` if active
- backs up `/etc/ssh/sshd_config` once and tests the new config before restarting
- warns you if it is about to change the port of your current SSH session
- leaves Pterodactyl Wings alone and refuses to take one of its ports
- also works in containers without systemd, where it starts `sshd` directly and
  stops if the port is already in use

## Pterodactyl

Pterodactyl Panel needs systemd, so it cannot run in this Railway container. On
a KVM VPS, run:

```bash
sudo bash pterodactyl/install-vps.sh
```

See [pterodactyl/README.md](pterodactyl/README.md) for the requirements.

## Development

| Path | Purpose |
| ---- | ------- |
| `Dockerfile` | Builds the image from `OS` and `VERSION` |
| `entrypoint.sh` | Checks variables, sets up sshd and serves the dashboard |
| `vps/install.sh` | SSH installer for a normal VPS |
| `pterodactyl/` | Pterodactyl installer wrapper and guide |
| `tests/validate.sh` | Offline tests for `entrypoint.sh` |

Run the tests (no root access or Railway account needed):

```bash
sh tests/validate.sh
```
