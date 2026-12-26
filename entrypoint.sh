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
import os, html, json, hashlib
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse
from http.cookies import SimpleCookie
import shutil
from datetime import timedelta

secret = os.environ.get("SSH_INFO_PASSWORD", "")
user = os.environ.get("SSH_INFO_USER", "")
hostport = os.environ.get("SSH_INFO_HOSTPORT", "")
ipport = os.environ.get("SSH_INFO_IPPORT", "")

LOGOS = {
    "ubuntu": ("ubuntu", "E95420"),
    "debian": ("debian", "A81D33"),
    "rockylinux": ("rockylinux", "10B981"),
    "oraclelinux": ("oracle", "F80000"),
    "almalinux": ("almalinux", "2563EB"),
    "fedora": ("fedora", "51A2DA"),
    "centos": ("centos", "7C3AED"),
}


def os_info():
    name = "Unknown OS"
    ident = ""
    try:
        with open("/etc/os-release") as f:
            for line in f:
                if line.startswith("PRETTY_NAME="):
                    name = line.split("=", 1)[1].strip().strip('"')
                elif line.startswith("ID="):
                    ident = line.split("=", 1)[1].strip().strip('"').lower()
    except OSError:
        pass
    return name, ident


def stats():
    osname, ident = os_info()
    s = {"os": osname}
    s["vcpu"] = str(os.cpu_count() or 0)
    try:
        with open("/proc/cpuinfo") as f:
            for line in f:
                if line.startswith("model name"):
                    s["cpu"] = line.split(":", 1)[1].strip()
                    break
    except OSError:
        pass
    mt = ma = None
    try:
        with open("/proc/meminfo") as f:
            for line in f:
                if line.startswith("MemTotal"):
                    mt = int(line.split()[1]) * 1024
                elif line.startswith("MemAvailable"):
                    ma = int(line.split()[1]) * 1024
    except OSError:
        pass
    if mt:
        s["ram"] = "%.1f GiB / %.1f GiB free" % (mt / 2**30, (ma or 0) / 2**30)
    try:
        du = shutil.disk_usage("/")
        s["disk"] = "%.1f GiB / %.1f GiB free" % (du.total / 2**30, du.free / 2**30)
    except OSError:
        pass
    vol = os.environ.get("RAILWAY_VOLUME_MOUNT_PATH", "")
    if vol and os.path.isdir(vol):
        try:
            vu = shutil.disk_usage(vol)
            s["volume"] = "%.1f GiB / %.1f GiB free (%s)" % (vu.total / 2**30, vu.free / 2**30, vol)
        except OSError:
            pass
    try:
        l1, l2, l3 = os.getloadavg()
        s["load"] = "%.2f %.2f %.2f" % (l1, l2, l3)
    except OSError:
        pass
    try:
        with open("/proc/uptime") as f:
            sec = float(f.read().split()[0])
        s["uptime"] = str(timedelta(seconds=sec)).split(".")[0]
    except OSError:
        pass
    return s


def ssh_cmd():
    if ipport:
        h, p = ipport.rsplit(":", 1)
        return "ssh -p %s %s@%s" % (p, user or "root", h)
    return ""


def token():
    return hashlib.sha256(("ssh-info:" + secret).encode()).hexdigest()


def page(body):
    return """<!doctype html>
<html lang="en" data-theme="dark"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>SSH Access</title>
<style>
:root{--bg:#0b1220;--card:#0f172a;--text:#e2e8f0;--muted:#94a3b8;--border:rgba(148,163,184,.22);--field:#0b1220;--hl:rgba(56,189,248,.12);--hlb:rgba(56,189,248,.45)}
html[data-theme=light]{--bg:#f1f5f9;--card:#ffffff;--text:#0f172a;--muted:#64748b;--border:#e2e8f0;--field:#f8fafc;--hl:rgba(2,132,199,.08);--hlb:rgba(2,132,199,.35)}
*{box-sizing:border-box}
body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:24px;
font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Helvetica,Arial,sans-serif;
background:var(--bg);color:var(--text);transition:background .25s,color .25s}
.card{width:100%;max-width:780px;background:var(--card);border:1px solid var(--border);border-radius:18px;
padding:26px;box-shadow:0 24px 60px rgba(0,0,0,.35)}
.head{display:flex;align-items:center;gap:14px;justify-content:space-between;flex-wrap:wrap}
.brand{display:flex;align-items:center;gap:12px}
.logo{width:44px;height:44px;border-radius:12px;display:flex;align-items:center;justify-content:center;overflow:hidden;flex:none}
.logo img{width:28px;height:28px;object-fit:contain}
h1{margin:0;font-size:19px}
.sub{color:var(--muted);font-size:13px;margin-top:2px}
.actions{display:flex;gap:8px;align-items:center}
button,a.btn{cursor:pointer;border:1px solid var(--border);background:transparent;color:var(--text);
border-radius:9px;padding:8px 12px;font-size:13px;text-decoration:none;display:inline-block}
button:hover,a.btn:hover{background:var(--hl)}
.btn.primary{background:#2563eb;border-color:#2563eb;color:#fff;width:100%;text-align:center;padding:11px;font-size:15px;border-radius:10px}
.btn.primary:hover{background:#1d4ed8}
.label{font-size:11px;letter-spacing:.08em;text-transform:uppercase;color:var(--muted);margin:20px 0 8px}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(168px,1fr));gap:12px}
.stat{background:var(--field);border:1px solid var(--border);border-radius:12px;padding:12px 14px}
.stat .k{font-size:11px;text-transform:uppercase;letter-spacing:.06em;color:var(--muted)}
.stat .v{font-size:15px;font-weight:600;margin-top:4px;word-break:break-word}
.stat.hl{background:var(--hl);border-color:var(--hlb)}
.mono{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace}
.code{display:flex;gap:8px;align-items:center;background:var(--field);border:1px solid var(--border);
border-radius:10px;padding:10px 12px;margin-top:8px}
.code code{flex:1;font-size:13px;overflow-wrap:anywhere}
input[type=password]{width:100%;padding:11px 12px;border-radius:10px;border:1px solid var(--border);
background:var(--field);color:var(--text);font-size:15px;margin:14px 0 12px}
.err{color:#f87171;font-size:13px;margin:8px 0}
.dot{width:8px;height:8px;border-radius:50%;background:#22c55e;display:inline-block;margin-right:6px}
</style></head><body><div class="card">""" + body + """</div></body></html>"""


def login(error=""):
    e = '<p class="err">' + error + '</p>' if error else ''
    return page('<div class="head"><div class="brand"><div class="logo" style="background:#2563eb">'
                '<img src="https://cdn.simpleicons.org/openssh/ffffff" alt=""></div>'
                '<div><h1>SSH Access</h1><div class="sub">Enter WEB_PASSWORD to continue</div></div></div>'
                '<div class="actions"><button onclick="toggleTheme()">Light / Dark</button></div></div>'
                + e + '<form method="post" action="/">'
                '<input type="password" name="password" placeholder="WEB_PASSWORD" autofocus>'
                '<button class="btn primary" type="submit">Unlock</button></form>'
                '<script>function toggleTheme(){var d=document.documentElement;var t=d.dataset.theme=="dark"?"light":"dark";d.dataset.theme=t;localStorage.setItem("theme",t)}(function(){var t=localStorage.getItem("theme");if(t)document.documentElement.dataset.theme=t})();</script>')


def dashboard():
    s = stats()
    osname, ident = os_info()
    slug, color = LOGOS.get(ident, ("linux", "64748B"))
    cmd = ssh_cmd()
    parts = []
    parts.append('<div class="head"><div class="brand">'
                 '<div class="logo" style="background:#' + color + '">'
                 '<img src="https://cdn.simpleicons.org/' + slug + '/ffffff" alt="" onerror="this.style.display=\'none\'">'
                 '</div><div><h1>SSH Access</h1><div class="sub">' + html.escape(osname) + ' &middot; <span class="dot"></span>live</div></div></div>'
                 '<div class="actions"><button onclick="toggleTheme()">Light / Dark</button>'
                 '<a class="btn" href="/logout">Log out</a></div></div>')
    parts.append('<div class="label">SSH connection</div><div class="grid">')
    if user:
        parts.append('<div class="stat"><div class="k">User</div><div class="v mono">' + html.escape(user) + '</div></div>')
    if hostport:
        parts.append('<div class="stat"><div class="k">Endpoint</div><div class="v mono">' + html.escape(hostport) + '</div></div>')
    if ipport:
        parts.append('<div class="stat hl"><div class="k">SSH IPv4:PORT</div><div class="v mono" data-stat="ipport">' + html.escape(ipport) + '</div></div>')
    parts.append('</div>')
    if cmd:
        parts.append('<div class="label">Connect</div><div class="code"><code id="cmd" class="mono">' + html.escape(cmd) + '</code>'
                     '<button onclick="navigator.clipboard.writeText(document.getElementById(\'cmd\').innerText)">Copy</button></div>')
    if ipport:
        h, p = ipport.rsplit(":", 1)
        link = "ssh://" + (user or "root") + "@" + h + ":" + p
        parts.append('<div class="label">Open in app</div>'
                     '<a class="btn primary" href="' + html.escape(link) + '">Open in Termius</a>')
    parts.append('<div class="label">Live system</div><div class="grid">')
    for key, label in [("os", "OS"), ("vcpu", "vCPU"), ("cpu", "CPU"), ("ram", "RAM"), ("disk", "DISK"), ("volume", "VOLUME DISK"), ("load", "LOAD"), ("uptime", "UPTIME")]:
        if key in s:
            v = html.escape(s[key])
        else:
            v = "&mdash;"
        parts.append('<div class="stat"><div class="k">' + label + '</div><div class="v" data-stat="' + key + '">' + v + '</div></div>')
    parts.append('</div>')
    parts.append('<script>function toggleTheme(){var d=document.documentElement;var t=d.dataset.theme=="dark"?"light":"dark";d.dataset.theme=t;localStorage.setItem("theme",t)}'
                 '(function(){var t=localStorage.getItem("theme");if(t)document.documentElement.dataset.theme=t})();'
                 'async function refresh(){try{var r=await fetch("/api/stats");if(!r.ok)return;var d=await r.json();'
                 'document.querySelectorAll("[data-stat]").forEach(function(e){var k=e.getAttribute("data-stat");if(d[k])e.textContent=d[k];});}catch(e){}}'
                 'setInterval(refresh,3000);</script>')
    return page("".join(parts))


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body, ctype="text/html; charset=utf-8"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.end_headers()
        self.wfile.write(body.encode())

    def _authed(self):
        raw = self.headers.get("Cookie", "")
        c = SimpleCookie()
        try:
            c.load(raw)
        except Exception:
            return False
        m = c.get("auth")
        return bool(m and m.value == token())

    def do_GET(self):
        path = urlparse(self.path).path
        if path == "/api/stats":
            if not self._authed():
                self._send(401, '{"error":"unauthorized"}', "application/json")
                return
            d = stats()
            d["ipport"] = ipport
            self._send(200, json.dumps(d), "application/json")
            return
        if path == "/logout":
            self.send_response(302)
            self.send_header("Set-Cookie", "auth=; Path=/; Max-Age=0; HttpOnly; SameSite=Lax")
            self.send_header("Location", "/")
            self.end_headers()
            return
        if path == "/" or path == "":
            self._send(200, dashboard() if self._authed() else login())
            return
        self._send(404, "not found", "text/plain; charset=utf-8")

    def do_POST(self):
        if urlparse(self.path).path != "/":
            self._send(404, "not found", "text/plain; charset=utf-8")
            return
        try:
            length = int(self.headers.get("Content-Length", 0) or 0)
        except ValueError:
            length = 0
        raw = self.rfile.read(length).decode("utf-8", "replace")
        pw = parse_qs(raw).get("password", [""])[0]
        if secret and pw == secret:
            body = dashboard()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Set-Cookie", "auth=" + token() + "; Path=/; HttpOnly; SameSite=Lax")
            self.end_headers()
            self.wfile.write(body.encode())
        else:
            self._send(401, login("Wrong password"))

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
