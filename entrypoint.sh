#!/bin/sh
# Ubuntu 24.04 SSH server entrypoint for Railway.
# All configuration comes from environment variables; nothing is baked in.
set -eu

die() {
  echo "entrypoint: $*" >&2
  exit 1
}

log() {
  echo "entrypoint: $*"
}

strip_zeros() {
  # Normalize leading zeros: 00022 -> 22, 000 -> 0 (POSIX, no bashisms).
  _v="$(printf '%s' "$1" | sed 's/^0*//')"
  printf '%s' "${_v:-0}"
}

valid_port() {
  # $1 = value, $2 = human-readable name
  case "$1" in
    '' | *[!0-9]*) die "$2 must be numbers only, got '$1'" ;;
  esac
  _port="$(( $(strip_zeros "$1") ))"
  [ "$_port" -ge 1 ] && [ "$_port" -le 65535 ] \
    || die "$2 must be between 1 and 65535, got '$1'"
  printf '%s' "$_port"
}

# ---- Variables -------------------------------------------------------------
SSH_USER="${SSH_USER:-root}"
SSH_PORT="${SSH_PORT:-2222}"
SSH_PASSWORD="${SSH_PASSWORD:-}"
# WEB_PASSWORD locks the browser info page (empty = info page disabled).
WEB_PASSWORD="${WEB_PASSWORD:-}"
# IP_PORT is the public proxy address in HOST:PORT form (e.g. the value
# Railway shows for the TCP proxy). SSH_ADDRESS is kept as a legacy alias.
IP_PORT="${IP_PORT:-}"
SSH_ADDRESS="${SSH_ADDRESS:-}"
IP_PORT_MANUAL=0
if [ -n "$IP_PORT" ]; then
  SSH_ADDRESS="$IP_PORT"
  IP_PORT_MANUAL=1
fi

# ---- SSH_USER --------------------------------------------------------------
case "$SSH_USER" in
  '' | *[!a-zA-Z0-9_.-]*) die "SSH_USER must be a valid username (letters, digits, . _ -), got '$SSH_USER'" ;;
esac
[ "${#SSH_USER}" -le 32 ] || die "SSH_USER is too long (max 32 characters)"

# ---- SSH_PASSWORD ----------------------------------------------------------
if [ -z "$SSH_PASSWORD" ]; then
  # 96 bits of randomness, rendered as 24 hex characters.
  SSH_PASSWORD="$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  log "SSH_PASSWORD not set; generated random password: ${SSH_PASSWORD}"
fi
# A newline would let a password inject a second chpasswd entry.
case "$SSH_PASSWORD" in
  *'
'*) die "SSH_PASSWORD must not contain a newline" ;;
esac

# ---- SSH_PORT --------------------------------------------------------------
SSH_PORT="$(valid_port "$SSH_PORT" "SSH_PORT")"

# ---- IP_PORT / SSH_ADDRESS (HOST:PORT) -------------------------------------
SSH_HOST=""
SSH_PUBLIC_PORT=""
if [ -z "$SSH_ADDRESS" ] \
  && [ -n "${RAILWAY_TCP_PROXY_DOMAIN:-}" ] \
  && [ -n "${RAILWAY_TCP_PROXY_PORT:-}" ]; then
  SSH_ADDRESS="${RAILWAY_TCP_PROXY_DOMAIN}:${RAILWAY_TCP_PROXY_PORT}"
  log "detected Railway TCP proxy ${SSH_ADDRESS}"
fi

[ -n "$SSH_ADDRESS" ] \
  || die "IP_PORT is required in HOST:PORT form (e.g. sakura.proxy.rlwy.net:18390); attach a Railway TCP proxy or set IP_PORT"

if [ -n "$SSH_ADDRESS" ]; then
  case "$SSH_ADDRESS" in
    *[[:space:]]*) die "IP_PORT must not contain whitespace, got '$SSH_ADDRESS'" ;;
  esac
  case "$SSH_ADDRESS" in
    *:*) ;;
    *) die "IP_PORT must be HOST:PORT (e.g. sakura.proxy.rlwy.net:18390), got '$SSH_ADDRESS'" ;;
  esac

  SSH_HOST="${SSH_ADDRESS%:*}"
  SSH_PUBLIC_PORT="${SSH_ADDRESS##*:}"
  [ -n "$SSH_HOST" ] \
    || die "IP_PORT must include a host before ':' (e.g. sakura.proxy.rlwy.net:18390), got '$SSH_ADDRESS'"
  SSH_PUBLIC_PORT="$(valid_port "$SSH_PUBLIC_PORT" "IP_PORT port")"

  case "$SSH_HOST" in
    *[!0-9.]*)
      # Hostname: lowercase, dot-separated labels of letters/digits/hyphens.
      # A trailing dot marks a fully-qualified name; drop it for the ssh command.
      case "$SSH_HOST" in
        *.) SSH_HOST="${SSH_HOST%.}" ;;
      esac
      SSH_HOST="$(printf '%s' "$SSH_HOST" | tr 'A-Z' 'a-z')"
      [ "${#SSH_HOST}" -le 253 ] \
        || die "IP_PORT hostname is too long, got '$SSH_ADDRESS'"
      printf '%s' "$SSH_HOST" | grep -Eq \
        '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$' \
        || die "IP_PORT has an invalid hostname, got '$SSH_ADDRESS'"
      ;;
    *)
      # IPv4 literal: exactly four octets, each 0-255.
      printf '%s' "$SSH_HOST" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' \
        || die "IP_PORT must be HOST:PORT (hostname or IPv4, e.g. sakura.proxy.rlwy.net:18390), got '$SSH_ADDRESS'"

      OLD_IFS="$IFS"
      IFS='.'
      NORMALIZED_IP=""
      for octet in $SSH_HOST; do
        _n="$(strip_zeros "$octet")"
        if [ "$_n" -gt 255 ]; then
          IFS="$OLD_IFS"
          die "IP_PORT has an invalid IPv4 octet '${octet}' in '${SSH_ADDRESS}'"
        fi
        if [ -z "$NORMALIZED_IP" ]; then
          NORMALIZED_IP="$_n"
        else
          NORMALIZED_IP="${NORMALIZED_IP}.${_n}"
        fi
      done
      IFS="$OLD_IFS"
      SSH_HOST="$NORMALIZED_IP"
      case "$SSH_HOST" in
        0.0.0.0 | 255.255.255.255)
          die "IP_PORT must be a connectable address, got '${SSH_ADDRESS}'" ;;
      esac
      ;;
  esac

  SSH_ADDRESS="${SSH_HOST}:${SSH_PUBLIC_PORT}"
  log "public endpoint IP_PORT=${SSH_ADDRESS}"
fi

# If the proxy is a hostname, resolve an IPv4 for clients that need a numeric
# address. Best-effort: DNS may be unavailable.
SSH_IPV4=""
case "$SSH_HOST" in
  '' | *[!0-9.]*)
    if command -v getent >/dev/null 2>&1; then
      SSH_IPV4="$(getent ahostsv4 "$SSH_HOST" 2>/dev/null | awk '{print $1; exit}')"
    fi
    ;;
esac

# ---- Optional: write the resolved IPv4 back into the IP_PORT variable ------
# Needs a Railway API token in RAILWAY_API_TOKEN and only runs when the
# address was auto-detected, so a manual IP_PORT is never overwritten.
if [ "$IP_PORT_MANUAL" -eq 0 ] && [ -n "$SSH_IPV4" ] \
  && [ -n "${RAILWAY_API_TOKEN:-}" ] \
  && [ -n "${RAILWAY_PROJECT_ID:-}" ] \
  && [ -n "${RAILWAY_ENVIRONMENT_ID:-}" ] \
  && command -v curl >/dev/null 2>&1; then
  _input="{\"projectId\":\"$RAILWAY_PROJECT_ID\",\"environmentId\":\"$RAILWAY_ENVIRONMENT_ID\",\"name\":\"IP_PORT\",\"value\":\"$SSH_IPV4:$SSH_PUBLIC_PORT\",\"skipDeploys\":true}"
  if [ -n "${RAILWAY_SERVICE_ID:-}" ]; then
    _input="{\"projectId\":\"$RAILWAY_PROJECT_ID\",\"environmentId\":\"$RAILWAY_ENVIRONMENT_ID\",\"serviceId\":\"$RAILWAY_SERVICE_ID\",\"name\":\"IP_PORT\",\"value\":\"$SSH_IPV4:$SSH_PUBLIC_PORT\",\"skipDeploys\":true}"
  fi
  _payload="{\"query\":\"mutation(\$input: VariableUpsertInput!) { variableUpsert(input: \$input) }\",\"variables\":{\"input\":$_input}}"
  if curl -sS -m 15 -X POST https://backboard.railway.com/graphql/v2 \
    -H "Authorization: Bearer ${RAILWAY_API_TOKEN}" \
    -H 'Content-Type: application/json' \
    -d "${_payload}" >/dev/null 2>&1; then
    log "wrote resolved IPv4 to IP_PORT variable: ${SSH_IPV4}:${SSH_PUBLIC_PORT}"
  else
    log "could not write the IP_PORT variable (Railway API call failed)"
  fi
fi

# ---- Set the password ------------------------------------------------------
# printf, not echo: passwords may contain backslashes.
if [ "$SSH_USER" = "root" ]; then
  printf '%s:%s\n' root "$SSH_PASSWORD" | chpasswd
else
  id -u "$SSH_USER" >/dev/null 2>&1 \
    || useradd -m -s /bin/bash "$SSH_USER"
  printf '%s:%s\n' "$SSH_USER" "$SSH_PASSWORD" | chpasswd
fi

# ---- Configure sshd --------------------------------------------------------
# sshd needs this at runtime; /run can be a fresh tmpfs on some platforms.
mkdir -p /run/sshd

mkdir -p /etc/ssh/sshd_config.d
if [ "$SSH_USER" = "root" ]; then
  PERMIT_ROOT_LOGIN="yes"
else
  PERMIT_ROOT_LOGIN="no"
fi

cat > /etc/ssh/sshd_config.d/00-railway.conf <<EOF
Port ${SSH_PORT}
PasswordAuthentication yes
PermitRootLogin ${PERMIT_ROOT_LOGIN}
PubkeyAuthentication yes
UsePAM no
EOF

# The drop-in is included first, so it wins over the distro defaults.
if [ -f /etc/ssh/sshd_config ] \
  && ! grep -q '^Include /etc/ssh/sshd_config.d' /etc/ssh/sshd_config; then
  sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
fi

# Host keys are generated per container start (Railway has no persistent disk).
ssh-keygen -A >/dev/null

# ---- Report ---------------------------------------------------------------
log "sshd listening on 0.0.0.0:${SSH_PORT} (user: ${SSH_USER})"
log "connect with: ssh -p ${SSH_PUBLIC_PORT} ${SSH_USER}@${SSH_HOST}"
DISPLAY_IPV4="${SSH_IPV4:-$SSH_HOST}"
log "SSH IPv4:PORT ${DISPLAY_IPV4}:${SSH_PUBLIC_PORT}"
if [ -n "$SSH_IPV4" ]; then
  log "connect with IPv4: ssh -p ${SSH_PUBLIC_PORT} ${SSH_USER}@${SSH_IPV4}"
fi

# ---- Optional info page ----------------------------------------------------
# Serves a tiny page with the SSH connection details so the IPv4 can be read
# in a browser. Port comes from Railway's PORT (HTTP domain) or the optional
# SSH_INFO_PORT variable; point the HTTP domain at the same port.
INFO_PORT="${SSH_INFO_PORT:-${PORT:-}}"
# Railway may inject PORT=2222 (the TCP port) even when an HTTP domain exists;
# in that case fall back to the domain's target port.
if [ -z "$INFO_PORT" ] || [ "$INFO_PORT" = "$SSH_PORT" ]; then
  if [ -n "${RAILWAY_PUBLIC_DOMAIN:-}" ]; then
    INFO_PORT="${SSH_INFO_PORT:-8080}"
  fi
fi
# The info page is locked behind WEB_PASSWORD: no password, no page.
if [ -n "$INFO_PORT" ] && [ "$INFO_PORT" != "$SSH_PORT" ] \
  && [ -n "$WEB_PASSWORD" ] \
  && command -v python3 >/dev/null 2>&1; then
  cat > /tmp/ssh-info.py <<'PY'
import os, html
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs
import shutil
from datetime import timedelta

secret = os.environ.get("SSH_INFO_PASSWORD", "")
user = os.environ.get("SSH_INFO_USER", "")
hostport = os.environ.get("SSH_INFO_HOSTPORT", "")
ipport = os.environ.get("SSH_INFO_IPPORT", "")


def system_info():
    lines = []
    try:
        with open("/etc/os-release") as f:
            for line in f:
                if line.startswith("PRETTY_NAME="):
                    lines.append("OS: " + line.split("=", 1)[1].strip().strip('"'))
                    break
    except OSError:
        pass
    vcpu = os.cpu_count() or 0
    lines.append("vCPU: %s" % vcpu)
    model = ""
    try:
        with open("/proc/cpuinfo") as f:
            for line in f:
                if line.startswith("model name"):
                    model = line.split(":", 1)[1].strip()
                    break
    except OSError:
        pass
    if model:
        lines.append("CPU: %s" % model)
    mem_t = mem_a = None
    try:
        with open("/proc/meminfo") as f:
            for line in f:
                if line.startswith("MemTotal"):
                    mem_t = int(line.split()[1]) * 1024
                elif line.startswith("MemAvailable"):
                    mem_a = int(line.split()[1]) * 1024
    except OSError:
        pass
    if mem_t:
        lines.append("RAM: %.1f GiB total / %.1f GiB available" % (mem_t / 2**30, (mem_a or 0) / 2**30))
    du = shutil.disk_usage("/")
    lines.append("DISK: %.1f GiB total / %.1f GiB free" % (du.total / 2**30, du.free / 2**30))
    vol = os.environ.get("RAILWAY_VOLUME_MOUNT_PATH", "")
    if vol and os.path.isdir(vol):
        try:
            vu = shutil.disk_usage(vol)
            lines.append("VOLUME DISK: %.1f GiB total / %.1f GiB free (%s)" % (vu.total / 2**30, vu.free / 2**30, vol))
        except OSError:
            pass
    l1, l2, l3 = os.getloadavg()
    lines.append("LOAD: %.2f %.2f %.2f" % (l1, l2, l3))
    try:
        with open("/proc/uptime") as f:
            up = timedelta(seconds=float(f.read().split()[0]))
        lines.append("UPTIME: %s" % str(up).split(".")[0])
    except OSError:
        pass
    return lines


def render():
    lines = ["SSH connection info", "", "user: " + user, "endpoint: " + hostport]
    if ipport:
        p = ipport.split(":")
        lines += ["SSH IPv4:PORT " + ipport,
                  "connect: ssh -p " + p[1] + " " + user + "@" + p[0]]
    lines += ["", "system"] + system_info()
    return "\n".join(lines) + "\n"


STYLE = "font-family:system-ui,sans-serif;max-width:640px;margin:40px auto;padding:0 16px"


def page(body):
    return ("<!doctype html><html><head><meta charset='utf-8'><title>SSH access</title></head>"
            "<body style='" + STYLE + "'>" + body + "</body></html>")


def login_form(error=""):
    msg = "" if not error else "<p style='color:#c00'>" + error + "</p>"
    return page("<h3>SSH access - enter WEB_PASSWORD</h3>" + msg +
                "<form method='post'><input type='password' name='password' "
                "placeholder='WEB_PASSWORD' autofocus style='font-size:16px;padding:8px'> "
                "<button type='submit' style='font-size:16px;padding:8px'>Open</button></form>")


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body):
        self.send_response(code)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(body.encode())

    def do_GET(self):
        self._send(200, login_form())

    def do_POST(self):
        try:
            length = int(self.headers.get("Content-Length", 0) or 0)
        except ValueError:
            length = 0
        raw = self.rfile.read(length).decode("utf-8", "replace")
        pw = parse_qs(raw).get("password", [""])[0]
        if secret and pw == secret:
            self._send(200, page("<pre style='white-space:pre-wrap'>" + html.escape(render()) + "</pre>"))
        else:
            self._send(401, login_form("Wrong password"))

    def log_message(self, *a):
        pass


HTTPServer(("0.0.0.0", int(os.environ["SSH_INFO_PORT"])), Handler).serve_forever()

PY
  SSH_INFO_USER="$SSH_USER" \
  SSH_INFO_HOSTPORT="${SSH_HOST}:${SSH_PUBLIC_PORT}" \
  SSH_INFO_IPPORT="${DISPLAY_IPV4}:${SSH_PUBLIC_PORT}" \
  SSH_INFO_PASSWORD="$WEB_PASSWORD" \
  SSH_INFO_PORT="$INFO_PORT" \
  python3 /tmp/ssh-info.py >/dev/null 2>&1 &
  log "info page served on port ${INFO_PORT} - open the domain and enter WEB_PASSWORD"
fi

exec /usr/sbin/sshd -D -e -p "${SSH_PORT}"
