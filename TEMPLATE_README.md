# Deploy and Host Ubuntu 24.04 SSH on Railway

Ubuntu 24.04 container running an OpenSSH server, reachable over Railway's TCP
proxy. Deploy, then SSH in as `root` with a password generated for you.

## About Hosting Ubuntu 24.04 SSH

Pick the OS image at deploy time:

- `OS`: `ubuntu` (default), `debian`, `rockylinux` or `oraclelinux`
- `VERSION` — the release tag for that image:
  - Ubuntu: `20.04`, `22.04`, `24.04`, `25.10` (any `ubuntu:` tag on Docker Hub)
  - Debian: `11`, `12`, `13` (any `debian:` tag)
  - Rocky Linux: `8`, `9` (any `rockylinux:` tag)
  - Oracle Linux: `8`, `9` (any `oraclelinux:` tag)

The chosen image is built and installed automatically; no manual steps. At boot the entrypoint
sets root's password from the `SSH_PASSWORD` variable and starts `sshd` on port
`2222`. Railway's TCP proxy forwards a public `host:port` to that port, so you can
connect from any terminal with a standard SSH client.

The service is stateless — everything is baked into the image and the password
comes from an environment variable, so redeploys are safe.

## Why Deploy Ubuntu 24.04 SSH

- A full Ubuntu 24.04 shell you can reach from anywhere with `ssh`.
- No local VM, no port forwarding, no VPN.
- Useful as a jump box, a scratch Linux box, or a base for long-running
  interactive tools (tmux, editors, build tools).
- Password is generated per-deployment; nothing secret lives in the repository.

## Common Use Cases

- Remote shell / jump host
- Long-running interactive workloads (tmux sessions, REPLs, compilers)
- Testing Linux commands on a clean Ubuntu 24.04 box
- A base image to extend with your own tooling before deploying

## Dependencies for Ubuntu 24.04 SSH

This template runs as a single service with a public TCP proxy. No database or
external service is required.

### Deployment Dependencies

- The template adds a TCP proxy on port `2222` automatically. The container
  auto-detects Railway's `RAILWAY_TCP_PROXY_DOMAIN`/`RAILWAY_TCP_PROXY_PORT`,
  prints the exact `ssh` login command, and resolves the proxy to an IPv4
  address (`SSH IPv4:PORT ...`). The generated domain serves an info page
  (vCPU, RAM, disk, SSH `IPv4:PORT`) that is locked behind `WEB_PASSWORD`:
  open `https://<domain>/` and enter `WEB_PASSWORD` in the password box.
- A persistent volume is mounted at `/data`; the info page shows its real
  capacity under **Volume disk**.
- `SSH_USER` defaults to `root` and can be left empty to use that default.
  `SSH_PORT` defaults to `2222`.
- The image is built from `Dockerfile` in
  `https://github.com/TailsXVIP/ubuntu-ssh-railway`.
- `openssh-server` and `passwd` are installed from Ubuntu 24.04 apt repositories
  during the build.
