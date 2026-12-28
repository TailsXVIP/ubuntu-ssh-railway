# Deploy and Host Ubuntu 24.04 SSH on Railway

A Linux server you can SSH into, deployed in one click. It runs Ubuntu 24.04 by default (Debian, Rocky Linux and Oracle Linux also work) and includes a password-protected web dashboard with your connection details and live system stats.

![Dashboard showing the SSH address, connect command and live system stats](https://raw.githubusercontent.com/TailsXVIP/ubuntu-ssh-railway/main/docs/dashboard.png)

## About Hosting Ubuntu 24.04 SSH

The template sets up the SSH server, a public TCP proxy, a web domain, a volume at `/data`, and generated passwords for you.

1. Click **Deploy** and wait for the build to finish.
2. Open the service's **Variables** tab and copy `SSH_PASSWORD`.
3. Open the **deploy logs** and copy the line that starts with `connect with: ssh`.
4. Run it in your terminal. It looks like this:

```bash
ssh -p PROXY_PORT root@PROXY_HOST
```

**Save your files in `/data`.** Files anywhere else, including packages you install, are lost when the service redeploys.

### Web dashboard

Open the service's public domain and enter `WEB_PASSWORD` from the **Variables** tab. You get:

- your SSH address and connect command, with copy buttons
- ready-made commands for file transfer, SFTP and port forwarding
- live CPU, memory, disk, volume and network stats
- five styles, with light and dark mode

### Variables

| Variable | Default | What it does |
| --- | --- | --- |
| `SSH_PASSWORD` | generated | Password for SSH login |
| `WEB_PASSWORD` | generated | Password for the web dashboard. Empty turns it off |
| `SSH_USER` | `root` | Login user, created if missing |
| `SSH_PORT` | `2222` | Port SSH listens on. The TCP proxy must use the same port |
| `ANTI_DDOS` | `false` | `true` limits login attempts and connections |
| `OS` | `ubuntu` | `ubuntu`, `debian`, `rockylinux` or `oraclelinux` |
| `VERSION` | `24.04` | Release of the chosen `OS` |

To use another system, change `OS` and `VERSION` together:

| `OS` | `VERSION` |
| --- | --- |
| `ubuntu` | `20.04`, `22.04`, `24.04`, `25.10` |
| `debian` | `12`, `13` |
| `rockylinux` | `8`, `9` |
| `oraclelinux` | `8`, `9` |

### Stay secure

Public SSH servers get constant login attempts from bots.

- Keep the generated passwords, or use long ones of your own.
- Set `ANTI_DDOS` to `true`.
- Use a non-root `SSH_USER`. This also turns off root login over SSH.

## Why Deploy Ubuntu 24.04 SSH

- Reach a Linux shell from anywhere with a normal SSH client.
- No local virtual machine, VPN or router setup.
- Passwords are generated for each deployment.
- Check the server from your phone or browser.

## Common Use Cases

- A remote shell or jump host
- Long-running scripts and terminal sessions
- Trying out Linux commands on a clean system
- A base to extend with your own tools

This is a container, not a full virtual machine. Software that needs systemd, such as Pterodactyl Panel, won't run in it.

## Dependencies for Ubuntu 24.04 SSH Hosting

- An SSH client, such as the one built into Windows, macOS and Linux, or Termius on a phone
- No database or other external service

### Deployment Dependencies

- [Source code and full documentation](https://github.com/TailsXVIP/ubuntu-ssh-railway)
- [Railway TCP proxy documentation](https://docs.railway.com/networking/tcp-proxy)

### Implementation Details

If SSH warns that the host key changed after you redeploy, remove the old key and connect again:

```bash
ssh-keygen -R "[PROXY_HOST]:PROXY_PORT"
```
