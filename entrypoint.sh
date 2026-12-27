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
ANTI_DDOS="${ANTI_DDOS:-false}"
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

# ---- ANTI_DDOS ------------------------------------------------------------
case "$(printf '%s' "$ANTI_DDOS" | tr 'A-Z' 'a-z')" in
  true | 1 | yes | on) ANTI_DDOS=1 ;;
  false | 0 | no | off | "") ANTI_DDOS=0 ;;
  *) die "ANTI_DDOS must be true or false, got '$ANTI_DDOS'" ;;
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

ANTI_DDOS_BLOCK=""
if [ "$ANTI_DDOS" = "1" ]; then
  ANTI_DDOS_BLOCK="MaxStartups 10:30:60
MaxAuthTries 3
LoginGraceTime 20
MaxSessions 10"
fi

cat > /etc/ssh/sshd_config.d/00-railway.conf <<EOF
Port ${SSH_PORT}
PasswordAuthentication yes
PermitRootLogin ${PERMIT_ROOT_LOGIN}
PubkeyAuthentication yes
UsePAM no
${ANTI_DDOS_BLOCK}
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
log "anti-ddos: $([ "$ANTI_DDOS" = "1" ] && echo enabled || echo disabled)"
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
import os, html, json, hashlib, time
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse
from http.cookies import SimpleCookie
import shutil
from datetime import timedelta

secret = os.environ.get("SSH_INFO_PASSWORD", "")
user = os.environ.get("SSH_INFO_USER", "")
hostport = os.environ.get("SSH_INFO_HOSTPORT", "")
ipport = os.environ.get("SSH_INFO_IPPORT", "")

GIB = 1024 ** 3


def _os_name():
    try:
        with open("/etc/os-release") as f:
            for line in f:
                if line.startswith("PRETTY_NAME="):
                    return line.split("=", 1)[1].strip().strip('"')
    except OSError:
        pass
    return "Linux"


def _os_slug():
    try:
        with open("/etc/os-release") as f:
            for line in f:
                if line.startswith("ID="):
                    return line.split("=", 1)[1].strip().strip('"').lower()
    except OSError:
        pass
    return "linux"


OS_NAME = _os_name()
OS_ID = _os_slug()
LOGOS = {
    "ubuntu": "ubuntu",
    "debian": "debian",
    "rockylinux": "rockylinux",
    "oraclelinux": "oracle",
}
LOGO_SLUG = LOGOS.get(OS_ID, "linux")


def cpu_model():
    try:
        with open("/proc/cpuinfo") as f:
            for line in f:
                if line.startswith("model name"):
                    return line.split(":", 1)[1].strip()
    except OSError:
        pass
    return ""


def uptime_str():
    try:
        with open("/proc/uptime") as f:
            sec = float(f.read().split()[0])
        return str(timedelta(seconds=sec)).split(".")[0]
    except OSError:
        pass
    return ""


_cpu_state = {"total": None, "idle": None}
def cpu_pct():
    try:
        with open("/proc/stat") as f:
            parts = f.readline().split()
        vals = [int(x) for x in parts[1:]]
        if not vals:
            return 0.0
        idle = vals[3] + (vals[4] if len(vals) > 4 else 0)
        total = sum(vals)
        prev = _cpu_state["total"]
        if prev is None:
            _cpu_state["total"] = total
            _cpu_state["idle"] = idle
            return 0.0
        dt = total - prev
        didle = idle - _cpu_state["idle"]
        _cpu_state["total"] = total
        _cpu_state["idle"] = idle
        if dt > 0:
            return round(max(0.0, min(100.0, 100.0 * (dt - didle) / dt)), 1)
    except (OSError, ValueError, IndexError):
        pass
    return 0.0


_net_state = {"rx": None, "tx": None, "t": None}
def net_stats():
    rx = tx = 0
    try:
        with open("/proc/net/dev") as f:
            lines = f.readlines()[2:]
        for line in lines:
            name, _, rest = line.partition(":")
            if name.strip() == "lo":
                continue
            fields = rest.split()
            if len(fields) > 8:
                rx += int(fields[0])
                tx += int(fields[8])
    except (OSError, ValueError, IndexError):
        return {}
    now = time.time()
    out = {"net_rx": fmt(rx), "net_tx": fmt(tx)}
    if _net_state["t"] is not None:
        dt = now - _net_state["t"]
        if dt > 0:
            out["net_rx_rate"] = fmt_rate(max(0, (rx - _net_state["rx"]) / dt))
            out["net_tx_rate"] = fmt_rate(max(0, (tx - _net_state["tx"]) / dt))
    _net_state.update(rx=rx, tx=tx, t=now)
    return out


def stats():
    d = {}
    d["os"] = OS_NAME
    d["vcpu"] = str(os.cpu_count() or 0)
    cm = cpu_model()
    if cm:
        d["cpu"] = cm
    try:
        mt = ma = None
        with open("/proc/meminfo") as f:
            for line in f:
                if line.startswith("MemTotal"):
                    mt = int(line.split()[1]) * 1024
                elif line.startswith("MemAvailable"):
                    ma = int(line.split()[1]) * 1024
        if mt:
            used = mt - (ma or 0)
            d["ram"] = "%s / %s used" % (fmt(used), fmt(mt))
            d["ram_pct"] = round(100.0 * used / mt, 1)
    except OSError:
        pass
    try:
        du = shutil.disk_usage("/")
        d["disk"] = "%s / %s used" % (fmt(du.used), fmt(du.total))
        d["disk_pct"] = round(100.0 * du.used / du.total, 1) if du.total else 0
    except OSError:
        pass
    vol = os.environ.get("RAILWAY_VOLUME_MOUNT_PATH", "")
    if vol and os.path.isdir(vol):
        try:
            vu = shutil.disk_usage(vol)
            d["volume"] = "%s / %s used  (%s)" % (fmt(vu.used), fmt(vu.total), vol)
            d["volume_pct"] = round(100.0 * vu.used / vu.total, 1) if vu.total else 0
        except OSError:
            pass
    try:
        l1, l2, l3 = os.getloadavg()
        d["load"] = "%.2f  %.2f  %.2f" % (l1, l2, l3)
    except OSError:
        pass
    up = uptime_str()
    if up:
        d["uptime"] = up
    d["cpu_usage"] = cpu_pct()
    d["cpu_usage_pct"] = d["cpu_usage"]
    d.update(net_stats())
    d["ipport"] = ipport
    return d


def fmt(n):
    if n >= GIB:
        return "%.1f GiB" % (n / GIB)
    return "%.0f MiB" % (n / 2 ** 20)


def fmt_rate(n):
    if n >= GIB:
        return "%.1f GiB/s" % (n / GIB)
    if n >= 2 ** 20:
        return "%.1f MiB/s" % (n / 2 ** 20)
    if n >= 2 ** 10:
        return "%.1f KiB/s" % (n / 2 ** 10)
    return "%.0f B/s" % n


def ssh_cmd():
    if ipport:
        h, p = ipport.rsplit(":", 1)
        return "ssh -p %s %s@%s" % (p, user or "root", h)
    return ""


def ssh_link():
    if ipport:
        h, p = ipport.rsplit(":", 1)
        return "ssh://%s@%s:%s" % (user or "root", h, p)
    return ""


def page(body, extra_js=""):
    return """<!doctype html>
<html lang="en" data-theme="dark"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>SSH Access</title>
<style>
:root{color-scheme:dark;--bg:#070d19;--bg2:#0d1830;--card:#0f1a2e;--card2:#13223c;--text:#e6edf7;
 --muted:#8ea0b8;--border:#22304a;--accent:#38bdf8;--accent2:#22d3ee;--btn:#2563eb;--bar1:#38bdf8;--bar2:#22d3ee}
[data-theme="light"]{color-scheme:light;--bg:#f1f5fb;--bg2:#e7eefb;--card:#ffffff;--card2:#f4f8ff;--text:#0f172a;
 --muted:#5f7189;--border:#dbe4f0;--accent:#0284c7;--accent2:#0891b2;--btn:#2563eb;--bar1:#0ea5e9;--bar2:#06b6d4}
*{box-sizing:border-box}
body{margin:0;min-height:100vh;padding:28px 16px;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Helvetica,Arial,sans-serif;
 color:var(--text);background:radial-gradient(1100px 500px at 50% -12%,var(--bg2),transparent),var(--bg)}
.wrap{max-width:820px;margin:0 auto}
.card{background:var(--card);border:1px solid var(--border);border-radius:18px;padding:22px;
 box-shadow:0 18px 44px rgba(2,8,23,.35)}
.top{display:flex;align-items:center;justify-content:space-between;gap:12px;margin-bottom:18px;flex-wrap:wrap}
.brand{display:flex;align-items:center;gap:12px}
.logo{width:42px;height:42px;border-radius:12px;display:flex;align-items:center;justify-content:center;
 background:linear-gradient(135deg,var(--accent),var(--accent2));flex:none}
.logo img{width:24px;height:24px;display:block}
h1{margin:0;font-size:19px}
.sub{margin:2px 0 0;color:var(--muted);font-size:12.5px}
.actions{display:flex;gap:8px;flex-wrap:wrap}
.chip{cursor:pointer;border:1px solid var(--border);background:var(--card2);color:var(--text);
 border-radius:999px;padding:8px 14px;font-size:13px;text-decoration:none}
.chip:hover{border-color:var(--accent)}
.label{font-size:11px;letter-spacing:.09em;text-transform:uppercase;color:var(--muted);margin:20px 0 8px}
.mono{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace}
.big{font-size:clamp(20px,4.5vw,30px);font-weight:700;letter-spacing:.02em}
.hl{background:linear-gradient(120deg,var(--accent),var(--accent2));-webkit-background-clip:text;background-clip:text;color:transparent}
.row{display:flex;gap:8px;align-items:center;flex-wrap:wrap;margin-top:12px}
.code{flex:1;min-width:240px;display:flex;gap:8px;align-items:center;background:var(--card2);
 border:1px solid var(--border);border-radius:12px;padding:10px 12px}
.code code{flex:1;font-size:13px;overflow-wrap:anywhere}
button,.btn{cursor:pointer;border:1px solid var(--border);background:var(--card2);color:var(--text);
 border-radius:10px;padding:9px 14px;font-size:13.5px;text-decoration:none;text-align:center}
.btn{background:var(--btn);border-color:var(--btn);color:#fff;font-weight:600}
button:hover{border-color:var(--accent)}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:12px}
.stat{background:var(--card2);border:1px solid var(--border);border-radius:14px;padding:14px}
 .stat .k{font-size:10.5px;letter-spacing:.08em;text-transform:uppercase;color:var(--muted);display:flex;align-items:center;gap:7px}
.ic{width:17px;height:17px;flex:none;color:var(--accent)}
.ic.spin{animation:icspin 4s linear infinite}
.ic.pulse{animation:icpulse 1.8s ease-in-out infinite}
.ic.move{animation:icmove 2s ease-in-out infinite}
@keyframes icspin{to{transform:rotate(360deg)}}
@keyframes icpulse{0%,100%{opacity:.45;transform:scale(.9)}50%{opacity:1;transform:scale(1.1)}}
@keyframes icmove{0%,100%{transform:translateX(-2px)}50%{transform:translateX(2px)}}
.stat .v{font-size:14.5px;font-weight:600;margin-top:5px;overflow-wrap:anywhere}
.bar{height:7px;border-radius:999px;background:var(--border);margin-top:10px;overflow:hidden}
.bar i{display:block;height:100%;border-radius:999px;background:linear-gradient(90deg,var(--bar1),var(--bar2));width:0;transition:width .6s}
.pct{font-size:11px;color:var(--muted);margin-top:5px}
.meta{color:var(--muted);font-size:12px;margin-top:12px}
footer{color:var(--muted);font-size:12px;text-align:center;margin-top:16px}
input[type=password]{width:100%;padding:12px 14px;border-radius:12px;border:1px solid var(--border);
 background:var(--card2);color:var(--text);font-size:15px;margin:6px 0 12px;outline:none}
input[type=password]:focus{border-color:var(--accent)}
.btn.w{width:100%;padding:12px;font-size:15px}
.err{color:#ef4444;font-size:13.5px;margin:2px 0 10px}
.center{display:flex;flex-direction:column;align-items:center;text-align:center;padding:34px 26px}
.center img{width:46px;height:46px;margin-bottom:12px}
""" + """
</style></head><body><div class="wrap">""" + body + """<footer>Live · refreshes every 3s</footer></div>
<script>
function toggleTheme(){var t=document.documentElement.dataset.theme==='dark'?'light':'dark';
 document.documentElement.dataset.theme=t;localStorage.setItem('theme',t)}
(function(){var t=localStorage.getItem('theme');if(t)document.documentElement.dataset.theme=t})();
""" + extra_js + """
</script></body></html>"""


def login(error=""):
    e = '<p class="err">' + error + '</p>' if error else ''
    body = ('<div class="card center"><div class="logo"><img src="https://cdn.simpleicons.org/openssh/ffffff" alt=""></div>'
            '<h1>SSH Access</h1><p class="sub">Enter the WEB_PASSWORD to view connection details and live system info.</p>'
            '<div style="width:100%">' + e +
            '<form method="post"><input type="password" name="password" placeholder="WEB_PASSWORD" autofocus>'
            '<button class="btn w" type="submit">Unlock</button></form></div></div>')
    return page(body)


def dashboard():
    s = stats()
    cmd = ssh_cmd()
    link = ssh_link()
    logo = "https://cdn.simpleicons.org/" + LOGO_SLUG + "/ffffff"
    parts = []
    # header
    parts.append('<div class="card">')
    parts.append('<div class="top"><div class="brand">'
                 '<div class="logo"><img src="' + logo + '" alt="" onerror="this.parentElement.style.background=\'#334\'"></div>'
                 '<div><h1>SSH Access</h1><p class="sub">' + html.escape(hostport) + '</p></div></div>'
                 '<div class="actions"><button class="chip" onclick="toggleTheme()">Light / Dark</button>'
                 '<a class="chip" href="/logout">Log out</a></div></div>')
    # hero
    parts.append('<div class="label">SSH IPv4:PORT</div>')
    parts.append('<div class="big mono hl" data-stat="ipport">' + html.escape(ipport) + '</div>')
    if cmd:
        parts.append('<div class="row"><div class="code"><code id="cmd" class="mono">' + html.escape(cmd) + '</code>'
                     '<button onclick="navigator.clipboard.writeText(document.getElementById(\'cmd\').innerText)">Copy</button></div>'
                     + ('<a class="btn" href="' + html.escape(link) + '">Open in Termius</a>' if link else '') + '</div>')
    parts.append('<div class="meta">user: <b>' + html.escape(user) + '</b> · endpoint: <b>' + html.escape(hostport) + '</b></div>')
    parts.append('</div>')
    # stats
    parts.append('<div class="label">System · live</div><div class="grid">')

    def card(key, label):
        v = s.get(key, "")
        return ('<div class="stat"><div class="k">' + ic(key) + label + '</div><div class="v" data-stat="' + key + '">'
                + html.escape(str(v)) + '</div></div>')

    parts.append(card("os", "OS"))
    parts.append(card("vcpu", "vCPU"))
    if "cpu" in s:
        parts.append(card("cpu", "CPU"))
    parts.append(bar_card("cpu_usage", "CPU USAGE", s))
    parts.append(bar_card("ram", "RAM", s))
    parts.append(bar_card("disk", "DISK", s))
    if "volume" in s:
        parts.append(bar_card("volume", "VOLUME DISK", s))
    parts.append(net_card(s))
    parts.append(card("load", "LOAD"))
    if "uptime" in s:
        parts.append(card("uptime", "UPTIME"))
    parts.append('</div>')
    js = """
async function refresh(){try{var r=await fetch('/api/stats');if(!r.ok)return;var d=await r.json();
 document.querySelectorAll('[data-stat]').forEach(function(e){var k=e.getAttribute('data-stat');if(k in d)e.textContent=d[k]});
 document.querySelectorAll('[data-bar]').forEach(function(e){var k=e.getAttribute('data-bar');if(k in d)e.style.width=d[k]+'%'});
}catch(e){}}
refresh();setInterval(refresh,3000);
"""
    return page(''.join(parts), js)


def ic(k):
    s = '<svg class="ic %s" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">%s</svg>'
    icons = {
      "cpu_usage": ("spin", '<rect x="6" y="6" width="12" height="12" rx="2"/><path d="M9 2v4M15 2v4M9 18v4M15 18v4M2 9h4M2 15h4M18 9h4M18 15h4"/>'),
      "ram": ("pulse", '<rect x="2" y="7" width="20" height="10" rx="2"/><path d="M6 10v4M10 10v4M14 10v4M18 10v4"/>'),
      "disk": ("spin", '<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="2"/><path d="M12 3v3M21 12h-3M12 21v-3M3 12h3"/>'),
      "volume": ("spin", '<ellipse cx="12" cy="6" rx="8" ry="3"/><path d="M4 6v12c0 1.7 3.6 3 8 3s8-1.3 8-3V6"/><path d="M4 12c0 1.7 3.6 3 8 3s8-1.3 8-3"/>'),
      "net": ("move", '<path d="M4 12h16M16 8l4 4-4 4M8 16l-4-4 4-4"/>'),
      "load": ("pulse", '<path d="M4 18a8 8 0 1 1 16 0"/><path d="M12 18l4-6"/><circle cx="12" cy="18" r="1"/>'),
      "uptime": ("spin", '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>'),
      "os": ("pulse", '<rect x="3" y="3" width="18" height="18" rx="3"/><path d="M8 12h8M12 8v8"/>'),
      "vcpu": ("pulse", '<rect x="5" y="5" width="14" height="14" rx="2"/><path d="M9 9h6v6H9z"/>'),
    }
    v = icons.get(k)
    if not v:
        return ""
    cls, body = v
    return s % (cls, body)


def net_card(s):
    def g(k):
        return html.escape(str(s.get(k, "-")))
    return ('<div class="stat"><div class="k">' + ic("net") + 'NETWORK</div>'
            '<div class="v"><span data-stat="net_rx_rate">' + g("net_rx_rate") + '</span> ↓ · '
            '<span data-stat="net_tx_rate">' + g("net_tx_rate") + '</span> ↑</div>'
            '<div class="pct">RX <span data-stat="net_rx">' + g("net_rx") + '</span>'
            ' · TX <span data-stat="net_tx">' + g("net_tx") + '</span></div></div>')


def bar_card(key, label, s=None):
    s = s or stats()
    s_now = s.get(key, "")
    pct = s.get(key + "_pct", 0)
    return ('<div class="stat"><div class="k">' + ic(key) + label + '</div><div class="v" data-stat="' + key + '">'
            + html.escape(str(s_now)) + '</div>'
            '<div class="bar"><i data-bar="' + key + '_pct" style="width:' + str(pct) + '%"></i></div>'
            '<div class="pct" data-stat="' + key + '_pct">' + str(pct) + '% used</div></div>')


def token():
    return hashlib.sha256(("sshinfo:" + secret).encode()).hexdigest()


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body, ctype="text/html; charset=utf-8", headers=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        for k, v in (headers or []):
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body.encode())

    def _authed(self):
        c = SimpleCookie()
        try:
            c.load(self.headers.get("Cookie", ""))
        except Exception:
            return False
        m = c.get("auth")
        return m is not None and m.value == token()

    def do_GET(self):
        path = urlparse(self.path).path
        if path == "/api/stats":
            if not self._authed():
                self._send(401, "{}", "application/json")
                return
            self._send(200, json.dumps(stats()), "application/json")
        elif path == "/logout":
            self.send_response(302)
            self.send_header("Set-Cookie", "auth=; Path=/; Max-Age=0; HttpOnly; SameSite=Lax")
            self.send_header("Location", "/")
            self.end_headers()
        elif path == "/":
            if self._authed():
                self._send(200, dashboard())
            else:
                self._send(200, login())
        else:
            self._send(404, "not found", "text/plain")

    def do_POST(self):
        if urlparse(self.path).path != "/":
            self._send(404, "not found", "text/plain")
            return
        try:
            length = int(self.headers.get("Content-Length", 0) or 0)
        except ValueError:
            length = 0
        raw = self.rfile.read(length).decode("utf-8", "replace")
        pw = parse_qs(raw).get("password", [""])[0]
        if secret and pw == secret:
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Set-Cookie", "auth=" + token() + "; Path=/; HttpOnly; SameSite=Lax")
            self.end_headers()
            self.wfile.write(dashboard().encode())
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
