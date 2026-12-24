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
4. Put that proxy address in the `IP_PORT` variable as `HOST:PORT` (e.g.
   `sakura.proxy.rlwy.net:18390` or `203.0.113.10:12345`). If `IP_PORT` is
   unset, the container auto-detects Railway's `RAILWAY_TCP_PROXY_DOMAIN` +
   `RAILWAY_TCP_PROXY_PORT` and prints the exact `ssh` command at boot.
5. Connect:

```bash
ssh -p <TCP_PROXY_PORT> root@<TCP_PROXY_HOST>
# password: the value of SSH_PASSWORD
```

## Variables

| Variable       | Required | Default | Description                                      |
| -------------- | -------- | ------- | ------------------------------------------------ |
| `SSH_PASSWORD` | no       | random  | Password for the SSH user. If unset, a random 24-char password is generated and logged |
| `IP_PORT`      | no       | auto    | Public proxy endpoint `IPv4:PORT` or `hostname:PORT` (e.g. `203.0.113.10:12345`). Auto-detected from Railway's TCP proxy when omitted; the resolved IPv4 is logged at boot |
| `SSH_USER`     | no       | `root`  | Login user (letters, digits, `. _ -`, max 32). Created if it does not exist |
| `SSH_PORT`     | no       | `2222`  | Port sshd listens on — point the TCP proxy here  |
| `SSH_ADDRESS`  | no       | –       | Legacy alias for `IP_PORT`                       |

Every variable is validated at boot. `IP_PORT` accepts a hostname (e.g.
`sakura.proxy.rlwy.net`) or IPv4 address (four octets, 0-255) followed by a
port from 1 to 65535 (e.g. `sakura.proxy.rlwy.net:18390` or
`203.0.113.10:12345`). Bare `IP` values and out-of-range octets/ports are
rejected. If `IP_PORT` is unset, Railway's
`RAILWAY_TCP_PROXY_DOMAIN`/`RAILWAY_TCP_PROXY_PORT` are used; with no address
at all the container stops with a clear error. The log prints the exact login
command (`ssh -p <PORT> <user>@<HOST>`).

### Optional: write the IPv4 back into `IP_PORT`

If you add a `RAILWAY_API_TOKEN` variable (a Railway API token), the container
writes the resolved `IPv4:PORT` into the `IP_PORT` variable after deploy, so
the address is visible in the Variables tab. It only runs when `IP_PORT` was
auto-detected — a manual value is never overwritten.

Generate the password with Railway's secret generator:

```bash
railway variables --set "SSH_USER=root" --set 'SSH_PASSWORD=${{secret(24)}}'
railway variables --set "IP_PORT=sakura.proxy.rlwy.net:18390"   # public proxy HOST:PORT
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
