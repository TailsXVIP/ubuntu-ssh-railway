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
   `ssh` command, resolves the IPv4 (`SSH IPv4:PORT ...`), and can serve a
   browser info page via `SSH_INFO_PORT`.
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
| `SSH_ADDRESS`  | no       | –       | Optional manual override `HOST:PORT` (hostname or IPv4). Usually left unset — auto-detected |

Every variable is validated at boot. `SSH_ADDRESS` (if you set it) accepts a
hostname (e.g. `sakura.proxy.rlwy.net`) or IPv4 address (four octets, 0-255)
followed by a port from 1 to 65535. Bare `IP` values and out-of-range
octets/ports are rejected. If `SSH_ADDRESS` is unset, Railway's
`RAILWAY_TCP_PROXY_DOMAIN`/`RAILWAY_TCP_PROXY_PORT` are used; with no address
at all the container stops with a clear error. The log prints the exact login
command plus `SSH IPv4:PORT <ipv4>:<port>`.

### Optional: write the IPv4 into a variable

If you add a `RAILWAY_API_TOKEN` variable (a Railway API token), the container
writes the resolved `IPv4:PORT` into the `IP_PORT` variable after deploy, so
the address is visible in the Variables tab. It only runs when the address was
auto-detected — a manual `SSH_ADDRESS` is never overwritten.

Generate the password with Railway's secret generator:

```bash
railway variables --set "SSH_USER=root" --set 'SSH_PASSWORD=${{secret(24)}}'
railway variables --set "SSH_INFO_PORT=8080"   # optional: browser info page port
```

Then read it back:

```bash
railway variables --kv | grep SSH_PASSWORD
```

## Testing

`sh tests/validate.sh` runs the entrypoint offline against stubbed system
commands and checks the accepted/rejected variable values and the printed
`ssh` command. No root or Railway account is needed.

## Notes

- sshd listens on port `2222` (`SSH_PORT` overrides it); point the Railway TCP
  proxy at the same port.
- `PermitRootLogin` is only enabled when `SSH_USER` is `root`.
- This template enables password auth. For anything beyond testing, switch
  `SSH_USER` to a non-root user or add an SSH key.
