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
# Page colours follow the distro (values are the ID field of /etc/os-release).
OS_THEME = {
    "ubuntu": "ubuntu",
    "debian": "debian",
    "rocky": "rocky",
    "ol": "oracle",
}.get(OS_ID, "linux")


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
            out["net_rx_bps"] = max(0, (rx - _net_state["rx"]) / dt)
            out["net_tx_bps"] = max(0, (tx - _net_state["tx"]) / dt)
            out["net_rx_rate"] = fmt_rate(out["net_rx_bps"])
            out["net_tx_rate"] = fmt_rate(out["net_tx_bps"])
    _net_state.update(rx=rx, tx=tx, t=now)
    return out


_stats_cache = {"t": 0.0, "d": None}
def stats():
    # Rates are measured between samples, so viewers polling at the same moment
    # must share one sample instead of shrinking each other's interval.
    now = time.monotonic()
    if _stats_cache["d"] is None or now - _stats_cache["t"] >= 2:
        _stats_cache.update(t=now, d=read_stats())
    return _stats_cache["d"]


def read_stats():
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


OS_LABEL = {"ubuntu": "Ubuntu", "debian": "Debian", "rocky": "Rocky", "oracle": "Oracle"}.get(OS_THEME, "Classic")
STYLES = [("distro", OS_LABEL), ("terminal", "Terminal"), ("glass", "Glass"), ("minimal", "Minimal"), ("snow", "Snow")]

CSS = """
:root{--field:#2c0b22;--field2:#47133a;--accent:#e95420;--on:#1b0614;--soft:#dccbd5;
 --bg:#f6f3f5;--ink:#1d1a1c;--muted:#645c61;--line:#e5dee2;--card:#fff;--card2:#f6f1f4;--track:#ebe4e8;
 --hero:linear-gradient(155deg,var(--field2),var(--field) 70%);--hink:#fff;--hsoft:var(--soft);
 --hcard:rgba(255,255,255,.07);--hline:rgba(255,255,255,.18);--term:#120d10;--tbar:#2a2327;--radius:16px;
 --shadow:0 1px 2px rgba(20,10,16,.05),0 10px 28px rgba(20,10,16,.06);
 --font:Ubuntu,system-ui,-apple-system,"Segoe UI",Roboto,Helvetica,Arial,sans-serif;
 --mono:ui-monospace,"Ubuntu Mono","SF Mono",SFMono-Regular,Menlo,Consolas,monospace;
 --snow:#8db3da;--ok:#16a34a;--warn:#d97706;--bad:#dc2626;color-scheme:light}
[data-os=debian]{--field:#33071b;--field2:#560c2e;--accent:#d70a53;--on:#fff}
[data-os=rocky]{--field:#05291f;--field2:#0a4535;--accent:#10b981;--on:#04231a;--soft:#c0d8cf}
[data-os=oracle]{--field:#30100b;--field2:#531d14;--accent:#c74634;--on:#fff;--soft:#dfcac6}
[data-os=linux]{--field:#17191d;--field2:#2b2f36;--accent:#f5c211;--on:#17191d;--soft:#cdd0d6}
[data-theme=dark]{--bg:#0f0d0f;--ink:#f3eff1;--muted:#a99fa5;--line:#2c272a;--card:#181518;--card2:#211d20;
 --track:#2d272b;--shadow:none;--snow:#fff;color-scheme:dark}
:root[data-style=terminal]{--bg:#020803;--ink:#b9f6c4;--muted:#62a46f;--line:#133b1e;--card:#041207;--card2:#061a0b;
 --track:#0d2c15;--accent:#39ff6a;--on:#021006;--hero:repeating-linear-gradient(0deg,rgba(57,255,106,.04) 0 1px,transparent 1px 4px),#020803;
 --hink:#d7ffde;--hsoft:#6fbf7d;--hcard:#041207;--hline:#17602a;--term:#010501;--tbar:#06200d;--radius:4px;
 --shadow:none;--snow:#b9f6c4;--font:var(--mono);color-scheme:dark}
:root[data-style=glass]{--bg:radial-gradient(900px 600px at 8% -8%,#a5dde9,transparent 60%),radial-gradient(800px 620px at 100% 0,#c3cff3,transparent 55%),#eaf1f6;
 --ink:#0d1b2a;--muted:#4b5e70;--line:rgba(13,27,42,.1);--card:rgba(255,255,255,.55);--card2:rgba(255,255,255,.65);
 --track:rgba(13,27,42,.1);--accent:#0f766e;--on:#fff;--hero:transparent;--hink:#0d1b2a;--hsoft:#4b5e70;
 --hcard:rgba(255,255,255,.55);--hline:rgba(255,255,255,.85);--term:#0d1b2a;--tbar:#1c2e40;--radius:22px;
 --shadow:0 10px 30px rgba(13,27,42,.08)}
:root[data-style=glass][data-theme=dark]{--bg:radial-gradient(900px 600px at 8% -8%,#0f4c5c,transparent 60%),radial-gradient(800px 620px at 100% 0,#1e3a8a,transparent 55%),#07111c;
 --ink:#e6f1f8;--muted:#90a7b9;--line:rgba(255,255,255,.1);--card:rgba(255,255,255,.06);--card2:rgba(255,255,255,.07);
 --track:rgba(255,255,255,.1);--accent:#5eead4;--on:#042f2e;--hink:#e6f1f8;--hsoft:#90a7b9;
 --hcard:rgba(255,255,255,.06);--hline:rgba(255,255,255,.14);--term:rgba(2,8,14,.75);--tbar:rgba(255,255,255,.07);--shadow:none}
:root[data-style=minimal]{--bg:#fff;--ink:#111;--muted:#666;--line:#e6e6e6;--card:#fff;--card2:#f6f6f6;--track:#ededed;
 --accent:#2563eb;--on:#fff;--hero:#fff;--hink:#111;--hsoft:#666;--hcard:#fafafa;--hline:#e6e6e6;--term:#111;
 --tbar:#262626;--radius:10px;--shadow:none}
:root[data-style=minimal][data-theme=dark]{--bg:#0b0b0c;--ink:#ededed;--muted:#9a9a9a;--line:#232325;--card:#111113;
 --card2:#18181b;--track:#232325;--accent:#60a5fa;--on:#0b1220;--hero:#0b0b0c;--hink:#ededed;--hsoft:#9a9a9a;
 --hcard:#111113;--hline:#26262a;--term:#000;--tbar:#1c1c1f}
:root[data-style=snow]{--field:#0b2a4a;--field2:#1d5a8c;--soft:#cfe3f5;--bg:#eef5fb;--ink:#10263b;--muted:#4c6479;
 --line:#d3e2ef;--card:#fff;--card2:#f1f7fc;--track:#dce9f4;--accent:#0369a1;--on:#fff;--hero:linear-gradient(180deg,#0b2a4a,#1d5a8c);
 --term:#081a2c;--tbar:#16324c;--radius:18px;--shadow:0 1px 2px rgba(11,42,74,.05),0 10px 28px rgba(11,42,74,.08)}
:root[data-style=snow] .hero{--accent:#7dd3fc;--on:#082f49}
:root[data-style=snow][data-theme=dark]{--bg:#07131f;--ink:#e8f3fc;--muted:#93acc2;--line:#1b3044;--card:#0d1e2e;--card2:#13283b;
 --track:#1b3348;--accent:#7dd3fc;--on:#082f49;--hero:linear-gradient(180deg,#050f1a,#0f3250);--term:#030b13;--tbar:#10283d;--shadow:none}
*{box-sizing:border-box;min-width:0}
body{margin:0;min-height:100vh;background:var(--bg);background-attachment:fixed;color:var(--ink);
 font:16px/1.5 var(--font);overflow-x:hidden}
h1,h2,h3,p,dl,dd{margin:0}
button,select,input{font:inherit;color:inherit}
.in{max-width:1180px;margin:0 auto;padding:0 max(4.5vw,16px);position:relative}
:focus-visible{outline:3px solid var(--accent);outline-offset:2px}
.vh{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap}
.hero{background:var(--hero);color:var(--hink);position:relative;overflow:hidden;padding-bottom:clamp(28px,5vw,60px)}
[data-style=minimal] .hero,[data-style=terminal] .hero{border-bottom:1px solid var(--line)}
.glyph{position:absolute;right:-30px;bottom:-40px;width:min(42vw,560px);pointer-events:none;opacity:.3}
.glyph path{fill:none;stroke:var(--accent);stroke-width:20;stroke-linecap:square}
.glyph .cur{animation:blink 1.2s steps(1) infinite}
@keyframes blink{50%{opacity:0}}
[data-style=minimal] .glyph{display:none}
.bar{display:flex;align-items:center;gap:10px 16px;padding-top:16px;padding-bottom:16px}
.brand{display:flex;align-items:center;gap:10px;font-weight:700;white-space:nowrap}
.brand svg{width:34px;height:34px;flex:none}
.ctl{display:flex;align-items:center;gap:8px;margin-left:auto}
.ctl select,.ctl .ib,.ctl a{min-height:44px;border-radius:10px;border:1px solid var(--hline);background:var(--hcard);
 color:var(--hink);padding:0 13px;text-decoration:none;display:inline-flex;align-items:center;cursor:pointer;font-size:15px}
.ctl a:hover,.ctl .ib:hover,.ctl select:hover{border-color:var(--accent)}
.sel{position:relative;display:block}
.sel select{appearance:none;-webkit-appearance:none;padding-right:34px}
.sel::after{content:"";position:absolute;right:14px;top:50%;width:7px;height:7px;border:solid var(--hink);
 border-width:0 2px 2px 0;transform:translateY(-70%) rotate(45deg);pointer-events:none}
.ib{width:44px;justify-content:center;padding:0!important}
.ib svg{width:20px;height:20px}
.ib .sun,[data-theme=dark] .ib .moon{display:none}
[data-theme=dark] .ib .sun{display:block}
.ib[aria-pressed=true]{background:var(--accent);border-color:var(--accent);color:var(--on)}
#flakes{position:fixed;inset:0;width:100%;height:100%;pointer-events:none;z-index:9}
.ib:disabled{opacity:.4;cursor:not-allowed}
.ic{fill:none;stroke:currentColor;stroke-width:2;stroke-linecap:round;stroke-linejoin:round}
.hgrid{display:grid;grid-template-columns:minmax(0,1.4fr) minmax(0,1fr);gap:clamp(20px,3vw,40px);align-items:start;
 padding-top:clamp(12px,3vw,34px)}
.status{display:flex;align-items:center;gap:12px;flex-wrap:wrap;margin-bottom:16px}
.pill{display:inline-flex;align-items:center;gap:8px;padding:5px 12px;border-radius:999px;background:var(--hcard);
 border:1px solid var(--hline);font-size:14px;font-weight:600;white-space:nowrap}
.pill::before{content:"";width:8px;height:8px;border-radius:50%;background:var(--ok);box-shadow:0 0 0 4px rgba(22,163,74,.22)}
.pill.off::before{background:var(--bad);box-shadow:0 0 0 4px rgba(220,38,38,.22)}
.up,.lead,.tip{color:var(--hsoft)}
.up{font-size:14.5px}
.addr{font:700 clamp(26px,5vw,52px)/1.1 var(--mono);letter-spacing:-.02em;margin:2px 0 22px;overflow-wrap:anywhere}
[data-style=terminal] .addr,[data-style=terminal] h1,[data-style=terminal] .num,[data-style=terminal] .big{text-shadow:0 0 14px rgba(57,255,106,.45)}
.term{border-radius:var(--radius);overflow:hidden;background:var(--term);border:1px solid var(--hline);box-shadow:0 20px 50px rgba(0,0,0,.28)}
[data-style=minimal] .term,[data-style=glass] .term{box-shadow:none}
.tbar{display:flex;align-items:center;gap:7px;padding:10px 14px;background:var(--tbar);color:rgba(255,255,255,.72);font-size:13.5px}
[data-style=terminal] .tbar{color:var(--muted)}
.tbar i{width:11px;height:11px;border-radius:50%;background:rgba(255,255,255,.28)}
.tbar i:first-child{background:var(--accent)}
.tbar span{margin-left:8px;overflow-wrap:anywhere}
.tline{padding:18px 16px;font:clamp(15px,1.9vw,18px)/1.5 var(--mono);color:#fff;overflow-wrap:anywhere}
[data-style=terminal] .tline{color:var(--accent)}
.tline b{color:rgba(255,255,255,.5);font-weight:400;user-select:none}
.acts{display:flex;flex-wrap:wrap;gap:10px;margin-top:18px}
.btn{min-height:48px;padding:0 20px;border-radius:12px;border:2px solid var(--accent);background:var(--accent);color:var(--on);
 font-weight:600;cursor:pointer;display:inline-flex;align-items:center;justify-content:center;gap:9px;text-decoration:none;white-space:nowrap}
[data-style=terminal] .btn{border-radius:4px}
.btn:hover{filter:brightness(1.08)}
.btn.alt{background:transparent;color:var(--hink);border-color:var(--hline)}
.btn.alt:hover{border-color:var(--accent);filter:none}
.btn svg{width:18px;height:18px}
[data-copy] .ck,[data-copy].ok .cs{display:none}
[data-copy].ok .ck{display:block}
.conn,.box{background:var(--hcard);border:1px solid var(--hline);border-radius:var(--radius)}
.conn{padding:6px 18px 18px}
[data-style=glass] .card,[data-style=glass] .conn,[data-style=glass] .box{-webkit-backdrop-filter:blur(18px) saturate(1.3);backdrop-filter:blur(18px) saturate(1.3)}
h3{font-size:17px;line-height:1.3}
.conn h3{padding:14px 0 6px}
.kv{display:flex;align-items:center;gap:12px;padding:9px 0;border-top:1px solid var(--hline)}
.kv dt{color:var(--hsoft);font-size:14px;width:4.8em;flex:none}
.kv dd{flex:1;display:flex;align-items:center;gap:10px;font:600 14px/1.4 var(--mono)}
.kv dd span{flex:1;overflow-wrap:anywhere}
.cp{flex:none;width:44px;height:44px;border-radius:10px;border:1px solid var(--hline);background:transparent;cursor:pointer;
 display:grid;place-items:center;color:inherit}
.cp:hover{border-color:var(--accent)}
.cp svg{width:18px;height:18px}
.cp.ok{border-color:var(--ok);color:var(--ok)}
.tip{font-size:14.5px;margin-top:14px}
main.in{padding-top:clamp(26px,4vw,44px);padding-bottom:48px}
.head{display:flex;align-items:baseline;justify-content:space-between;flex-wrap:wrap;gap:4px 16px;margin-bottom:16px}
h2{font-size:clamp(22px,2.6vw,28px);line-height:1.2;letter-spacing:-.015em}
.upd,.k,.note,.d,.specs dt,.sub{color:var(--muted)}
.upd{font-size:14px}
.card{background:var(--card);border:1px solid var(--line);border-radius:var(--radius);padding:clamp(16px,2vw,22px);box-shadow:var(--shadow)}
.gauges{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,150px),1fr));gap:14px}
.gauge{display:flex;flex-direction:column;align-items:center;text-align:center;gap:6px}
.ring{position:relative;width:min(132px,100%);aspect-ratio:1;margin-bottom:6px}
.ring svg{display:block;width:100%;height:100%;transform:rotate(-90deg)}
.ring circle{fill:none;stroke-width:10}
.ring .t{stroke:var(--track)}
.ring .v{stroke:var(--accent);stroke-linecap:round;transition:stroke-dashoffset .6s,stroke .3s}
[data-style=glass] .ring .v{transition:none}
.gauge.warn .v{stroke:var(--warn)}
.gauge.bad .v{stroke:var(--bad)}
.num{position:absolute;inset:0;display:flex;align-items:center;justify-content:center;font-size:clamp(22px,3vw,27px);font-weight:700;
 letter-spacing:-.02em;font-variant-numeric:tabular-nums}
.gauge .k{color:var(--ink);font-weight:600}
.d{font-size:13.5px;overflow-wrap:anywhere;margin-top:2px}
.charts,.two{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:14px;margin-top:14px}
.two{grid-template-columns:minmax(0,1fr) minmax(0,1.15fr)}
.k{font-size:14.5px}
.big{font-size:clamp(26px,3.6vw,36px);font-weight:700;line-height:1.25;letter-spacing:-.02em;font-variant-numeric:tabular-nums}
.pair{display:flex;flex-wrap:wrap;gap:0 24px}
.pair .big{font-size:clamp(21px,2.8vw,28px);line-height:1.6}
.pair small{font-size:14px;font-weight:400;letter-spacing:0;color:var(--muted)}
.key{display:inline-block;width:18px;height:0;border-top:3px solid var(--accent);vertical-align:middle;margin-right:7px}
.key.tx{border-top:3px dashed var(--ink)}
.plot{display:block;width:100%;height:130px;margin:10px 0 7px;border-bottom:1px solid var(--line);
 background:repeating-linear-gradient(var(--line) 0 1px,transparent 1px 43px)}
.plot path{fill:none;stroke:var(--accent);stroke-width:2.5;stroke-linejoin:round;vector-effect:non-scaling-stroke}
.plot .area{fill:var(--accent);stroke:none;opacity:.18}
.plot .tx{stroke:var(--ink);stroke-width:2;stroke-dasharray:5 4}
.note{display:flex;justify-content:space-between;flex-wrap:wrap;gap:2px 14px;font-size:14px}
.specs{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,170px),1fr));gap:16px 24px;margin-top:14px}
.specs dt{font-size:14px}
.specs dd{font-weight:600;overflow-wrap:anywhere;font-variant-numeric:tabular-nums}
.sub{font-size:14px;margin-top:2px}
.cmds{list-style:none;margin:14px 0 0;padding:0;display:grid;gap:12px}
.cmds .k{display:block;margin-bottom:5px;font-size:14px}
.cmd{display:flex;align-items:center;gap:10px;background:var(--card2);border:1px solid var(--line);border-radius:10px;padding:4px 4px 4px 14px}
.cmd code{flex:1;font:14px/1.45 var(--mono);overflow-wrap:anywhere}
main .cp{border-color:var(--line)}
.gate{min-height:100vh;display:flex;flex-direction:column}
.gate .in{width:100%}
.gate .glyph{opacity:.22}
.gate .mid{flex:1;display:grid;place-items:center;padding-top:16px;padding-bottom:56px}
.box{position:relative;z-index:1;width:min(440px,100%);padding:clamp(22px,4vw,34px)}
.box h1{font-size:clamp(30px,5vw,40px);line-height:1.08;letter-spacing:-.025em;margin-bottom:10px}
.box label{display:block;font-weight:600;margin:24px 0 8px}
.pw{position:relative}
.pw input{width:100%;min-height:52px;padding:0 72px 0 15px;border-radius:12px;border:1px solid var(--hline);
 background:var(--card);color:var(--ink);font:16px var(--mono)}
[data-style=glass] .pw input{background:var(--card2)}
.pw button{position:absolute;right:4px;top:4px;min-height:44px;padding:0 12px;border:0;border-radius:9px;background:none;
 color:var(--muted);cursor:pointer;font-size:14px;font-weight:600}
.box .btn{width:100%;margin-top:14px}
.err{border:1px solid var(--bad);background:rgba(220,38,38,.15);font-weight:600;border-radius:10px;padding:10px 14px;margin-top:20px}
@media(max-width:900px){.hgrid{grid-template-columns:minmax(0,1fr)}}
@media(max-width:760px){.charts,.two{grid-template-columns:minmax(0,1fr)}.gate .glyph{width:70vw;bottom:-12vw}}
@media(max-width:560px){.brand span{display:none}.acts .btn{flex:1 1 200px}
 .gauges{grid-template-columns:minmax(0,1fr);gap:10px}.gauge{flex-direction:row;text-align:start;gap:16px}
 .ring{width:84px;flex:none;margin:0}.num{font-size:19px}.gauge .k{font-size:16px}.gt{flex:1}}
@media(max-width:430px){.bar{gap:8px}.ctl{gap:6px}.ctl select,.ctl a{font-size:14px;padding:0 9px}
 .sel select{padding-right:26px}.sel::after{right:11px}}
@media(prefers-reduced-motion:reduce){*{animation:none!important;transition:none!important}}
"""

# Everything is inline: the page makes no third-party requests.
GLYPH = ('<svg class="glyph" viewBox="0 0 240 200" aria-hidden="true">'
         '<path d="M30 40l60 60-60 60"/><path class="cur" d="M120 160h85"/></svg>')
MARK = ('<svg viewBox="0 0 34 34" aria-hidden="true"><rect width="34" height="34" rx="9" fill="var(--accent)"/>'
        '<path d="M9 11l6 6-6 6M18 23h7" fill="none" stroke="var(--on)" stroke-width="3"/></svg>')
BRAND = '<div class="brand">' + MARK + '<span>SSH Access</span></div>'
ICON = '<svg class="ic %s" viewBox="0 0 24 24" aria-hidden="true">%s</svg>'
COPY_ICONS = (ICON % ("cs", '<rect x="9" y="9" width="11" height="11" rx="2"/><path d="M5 15V6a2 2 0 0 1 2-2h9"/>')
              + ICON % ("ck", '<path d="M5 12.5l4.5 4.5L19 7.5"/>'))
THEME_BTN = ('<button type="button" class="ib" id="theme" aria-label="Switch theme">'
             + ICON % ("moon", '<path d="M20 14.5A8 8 0 0 1 9.5 4a8 8 0 1 0 10.5 10.5z"/>')
             + ICON % ("sun", '<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4'
                              'M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/>') + '</button>')
SNOW_BTN = ('<button type="button" class="ib" id="snow" aria-label="Snow" aria-pressed="false">'
            + ICON % ("flake", '<path d="M12 2v20M3.3 7l17.4 10M20.7 7L3.3 17M9 3.5l3 3 3-3M9 20.5l3-3 3 3'
                               'M3 11l4.1-1.1L6 5.8M21 13l-4.1 1.1 1.1 4.1M18 5.8l-1.1 4.1L21 11M6 18.2l1.1-4.1L3 13"/>')
            + '</button>')

HEAD_JS = ('(function(){var d=document.documentElement,t,s;try{t=localStorage.getItem("theme");s=localStorage.getItem("style")}catch(e){}'
           'd.dataset.theme=t||(matchMedia("(prefers-color-scheme: dark)").matches?"dark":"light");'
           'if(/^(distro|terminal|glass|minimal|snow)$/.test(s||""))d.dataset.style=s})()')

COMMON_JS = r"""
var $=function(i){return document.getElementById(i)},root=document.documentElement;
function save(k,v){try{localStorage.setItem(k,v)}catch(e){}}
function sync(){var t=$('theme'),term=root.dataset.style==='terminal';
 var l=term?'Terminal style is always dark':(root.dataset.theme==='dark'?'Switch to light mode':'Switch to dark mode');
 t.disabled=term;t.setAttribute('aria-label',l);t.title=l;$('style').value=root.dataset.style}
$('theme').onclick=function(){root.dataset.theme=root.dataset.theme==='dark'?'light':'dark';save('theme',root.dataset.theme);sync()};
$('style').onchange=function(){root.dataset.style=this.value;save('style',this.value);sync();snowSync()};
sync();
// Snow starts on in the Snow style and off in the others; each remembers its own choice. With reduced motion the flakes are drawn but stay still.
var snowSync=(function(){var b=$('snow'),still=matchMedia('(prefers-reduced-motion: reduce)'),on=false,cv,cx,fl=[],raf=0,last=0,w,h;
 function key(){return root.dataset.style==='snow'?'snow-style':'snow'}
 function load(){var v=null;try{v=localStorage.getItem(key())}catch(e){}on=v?v==='on':root.dataset.style==='snow';set()}
 function size(){var r=Math.min(2,devicePixelRatio||1),n;w=innerWidth;h=innerHeight;cv.width=w*r;cv.height=h*r;cx.setTransform(r,0,0,r,0,0);
  n=Math.min(140,Math.round(w*h/9000));fl.length=Math.min(fl.length,n);
  while(fl.length<n)fl.push({x:Math.random(),y:Math.random(),r:1+Math.random()*2.5,p:Math.random()*6.3})}
 function paint(t){var dt=still.matches?0:Math.min(50,t-last);last=t;cx.clearRect(0,0,w,h);
  cx.fillStyle=getComputedStyle(root).getPropertyValue('--snow').trim();
  fl.forEach(function(f){f.y+=dt*(.012+f.r*.012)/h;f.p+=dt*.0008;if(f.y*h>h+5){f.y=-5/h;f.x=Math.random()}
   cx.globalAlpha=.35+f.r*.15;cx.beginPath();cx.arc(f.x*w+Math.sin(f.p)*14,f.y*h,f.r,0,6.3);cx.fill()});
  raf=requestAnimationFrame(paint)}
 function set(){cancelAnimationFrame(raf);b.setAttribute('aria-pressed',String(on));b.title=on?'Turn snow off':'Turn snow on';
  if(cv)cv.remove();cv=null;if(!on)return;
  cv=document.createElement('canvas');cv.id='flakes';cv.setAttribute('aria-hidden','true');cx=cv.getContext('2d');
  document.body.appendChild(cv);size();last=performance.now();raf=requestAnimationFrame(paint)}
 b.onclick=function(){on=!on;save(key(),on?'on':'off');set()};
 addEventListener('resize',function(){if(cv)size()});load();return load})();
document.addEventListener('click',function(e){var b=e.target.closest('[data-copy]');if(!b)return;var t=b.getAttribute('data-copy'),l=b.querySelector('.lb');
 function done(ok){b.classList.toggle('ok',ok);if(l)l.textContent=ok?'Copied':'Copy failed';
  if($('say'))$('say').textContent=ok?'Copied to clipboard':'Copy failed. Select the text and copy it yourself.';
  clearTimeout(b._t);b._t=setTimeout(function(){b.classList.remove('ok');if(l)l.textContent=l.dataset.l},1800)}
 function fallback(){var a=document.createElement('textarea');a.value=t;a.setAttribute('readonly','');a.style.cssText='position:fixed;top:0;left:0;opacity:0';
  document.body.appendChild(a);a.select();var ok=false;try{ok=document.execCommand('copy')}catch(x){}a.remove();done(ok)}
 if(navigator.clipboard&&window.isSecureContext)navigator.clipboard.writeText(t).then(function(){done(true)},fallback);else fallback()});
"""


def page(body, extra_js=""):
    return ('<!doctype html><html lang="en" data-theme="light" data-style="distro" data-os="' + OS_THEME + '"><head>'
            '<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>SSH Access</title>'
            '<script>' + HEAD_JS + '</script><style>' + CSS + '</style></head><body>' + body
            + '<script>{' + COMMON_JS + extra_js + '}</script></body></html>')


def header(dash):
    opts = ''.join('<option value="' + v + '">' + html.escape(l) + '</option>' for v, l in STYLES)
    return ('<header class="in bar">' + BRAND + '<div class="ctl"><label class="sel"><span class="vh">Style</span>'
            '<select id="style">' + opts + '</select></label>' + SNOW_BTN + THEME_BTN
            + ('<a href="/logout">Log out</a>' if dash else '') + '</div></header>')


def copy_btn(text, label):
    return ('<button type="button" class="cp" data-copy="' + html.escape(text) + '" aria-label="Copy '
            + html.escape(label) + '" title="Copy">' + COPY_ICONS + '</button>')


def login(error=""):
    e = '<p class="err" role="alert">' + html.escape(error) + '</p>' if error else ''
    return page('<div class="hero gate">' + GLYPH + header(False) + '<main class="in mid"><div class="box">'
                '<h1>Unlock your server</h1>'
                '<p class="lead">Enter your web password to see the SSH address and live system stats.</p>'
                '<form method="post">' + e + '<label for="pw">Web password</label><div class="pw">'
                '<input id="pw" type="password" name="password" autocomplete="current-password" required autofocus>'
                '<button type="button" id="show" aria-pressed="false">Show</button></div>'
                '<button class="btn" type="submit">Unlock</button></form>'
                '<p class="tip">This is the WEB_PASSWORD variable of your service.</p></div></main></div>',
                LOGIN_JS)


LOGIN_JS = r"""
$('show').onclick=function(){var p=$('pw'),h=p.type==='password';p.type=h?'text':'password';
 this.textContent=h?'Hide':'Show';this.setAttribute('aria-pressed',String(h));p.focus()};
"""

DASH_JS = r"""
var N=60,cpu=[],rx=[],tx=[];
function push(a,v){a.push(+v||0);if(a.length>N)a.shift()}
function line(a,max){return a.map(function(v,i){
 return (i?'L':'M')+(600*(N-a.length+i)/(N-1)).toFixed(1)+' '+(126-120*Math.min(1,v/max)).toFixed(1)}).join('')}
function draw(p,a,max){var d=line(a,max);$(p).setAttribute('d',d);
 if($(p+'-area')&&a.length>1)$(p+'-area').setAttribute('d',d+'L600 130L'+(600*(N-a.length)/(N-1)).toFixed(1)+' 130Z')}
function rings(d){document.querySelectorAll('[data-ring]').forEach(function(c){var k=c.dataset.ring;if(!(k in d))return;
 var v=Math.max(0,Math.min(100,+d[k]||0)),g=c.closest('.gauge');c.style.strokeDashoffset=100-v;
 g.classList.toggle('warn',v>=75&&v<90);g.classList.toggle('bad',v>=90)})}
function live(ok){$('live').textContent=ok?'Online':'Reconnecting';$('live').className=ok?'pill':'pill off'}
async function refresh(){try{var r=await fetch('/api/stats',{cache:'no-store'});
 if(r.status===401){location.href='/';return}
 if(!r.ok)throw 0;var d=await r.json();
 document.querySelectorAll('[data-stat]').forEach(function(e){var k=e.dataset.stat;if(k in d&&e.textContent!==String(d[k]))e.textContent=d[k]});
 rings(d);push(cpu,d.cpu_usage);push(rx,d.net_rx_bps);push(tx,d.net_tx_bps);
 var m=Math.max.apply(null,rx.concat(tx,1024));
 draw('cpu',cpu,100);draw('rx',rx,m);draw('tx',tx,m);live(true);
 $('upd').textContent='Updated '+new Date().toLocaleTimeString()}catch(e){live(false)}}
setTimeout(function(){refresh();setInterval(refresh,3000)},800);
"""


def dashboard():
    s = stats()
    cmd = ssh_cmd()
    link = ssh_link()
    u = user or "root"
    host, port = ipport.rsplit(":", 1) if ":" in ipport else (ipport, "")
    vol = os.environ.get("RAILWAY_VOLUME_MOUNT_PATH", "") if "volume" in s else ""
    dest = vol.rstrip("/") or "~"

    def val(key):
        return '<span data-stat="' + key + '">' + html.escape(str(s.get(key, "-"))) + '</span>'

    def kv(label, value):
        if not value:
            return ""
        return ('<div class="kv"><dt>' + label + '</dt><dd><span>' + html.escape(value).replace('.', '.<wbr>').replace(':', ':<wbr>') + '</span>'
                + copy_btn(value, label) + '</dd></div>')

    def gauge(pkey, label, detail):
        if pkey not in s:
            return ""
        v = max(0.0, min(100.0, float(s.get(pkey) or 0)))
        cls = " bad" if v >= 90 else (" warn" if v >= 75 else "")
        return ('<div class="card gauge' + cls + '"><div class="ring"><svg viewBox="0 0 120 120" aria-hidden="true">'
                '<circle class="t" cx="60" cy="60" r="50"/><circle class="v" cx="60" cy="60" r="50" pathLength="100" '
                'stroke-dasharray="100" style="stroke-dashoffset:' + str(100 - v) + '" data-ring="' + pkey + '"/></svg>'
                '<div class="num">' + val(pkey) + '%</div></div><div class="gt"><div class="k">' + label + '</div>'
                '<div class="d">' + detail + '</div></div></div>')

    def spec(key, label):
        return '<div><dt>' + label + '</dt><dd>' + val(key) + '</dd></div>' if key in s else ""

    hero = ('<div class="hero">' + header(True) + '<section class="in hgrid"><div>'
            '<div class="status"><span class="pill" id="live" role="status">Online</span>'
            + ('<span class="up">Up ' + val("uptime") + '</span>' if "uptime" in s else '') + '</div>'
            '<p class="lead">SSH address</p><h1 class="addr" data-stat="ipport">' + html.escape(ipport) + '</h1>')
    if cmd:
        hero += ('<div class="term"><div class="tbar"><i></i><i></i><i></i><span>' + html.escape(u) + ' on '
                 + html.escape(OS_NAME) + '</span></div><div class="tline"><b>$ </b><code>' + html.escape(cmd)
                 + '</code></div></div><div class="acts"><button class="btn" type="button" data-copy="' + html.escape(cmd)
                 + '">' + COPY_ICONS + '<span class="lb" data-l="Copy command">Copy command</span></button>'
                 '<a class="btn alt" href="' + html.escape(link) + '">Open in SSH app</a></div>')
    hero += ('</div><aside class="conn"><h3>Connection details</h3><dl>' + kv("Host", host) + kv("Port", port)
             + kv("User", u) + kv("Hostname", hostport) + '</dl><p class="tip">Password: your SSH_PASSWORD variable, '
             'or the one in the deploy logs if you left it unset.</p></aside></section></div>')

    plot = '<svg class="plot" viewBox="0 0 600 130" preserveAspectRatio="none" aria-hidden="true">'
    charts = ('<section class="charts"><div class="card"><div class="k">CPU usage</div><div class="big">' + val("cpu_usage")
              + '%</div>' + plot + '<path class="area" id="cpu-area"/><path id="cpu"/></svg>'
              '<div class="note"><span>Last 3 minutes</span><span>Scale 0 to 100%</span></div></div>'
              '<div class="card"><div class="k">Network</div><div class="pair">'
              '<div class="big"><i class="key"></i>' + val("net_rx_rate") + ' <small>in</small></div>'
              '<div class="big"><i class="key tx"></i>' + val("net_tx_rate") + ' <small>out</small></div></div>'
              + plot + '<path class="area" id="rx-area"/><path id="rx"/><path class="tx" id="tx"/></svg>'
              '<div class="note"><span>Last 3 minutes</span><span>Total ' + val("net_rx") + ' in, ' + val("net_tx")
              + ' out</span></div></div></section>')

    cmds = ""
    if cmd and port:
        rows = [("Connect", cmd),
                ("Upload a file", "scp -P %s ./file.txt %s@%s:%s/" % (port, u, host, dest)),
                ("Download a file", "scp -P %s %s@%s:%s/file.txt ." % (port, u, host, dest)),
                ("Browse files", "sftp -P %s %s@%s" % (port, u, host)),
                ("Forward port 8080", "ssh -p %s -L 8080:localhost:8080 %s@%s" % (port, u, host))]
        cmds = ('<div class="card"><h3>Quick commands</h3><p class="sub">Replace file.txt with your own file.</p><ul class="cmds">'
                + ''.join('<li><span class="k">' + html.escape(l) + '</span><div class="cmd"><code>' + html.escape(c)
                          + '</code>' + copy_btn(c, l + ' command') + '</div></li>' for l, c in rows) + '</ul></div>')

    body = ('<main class="in"><div class="head"><h2>System</h2><span class="upd" id="upd">Updates every 3 seconds</span></div>'
            '<section class="gauges">' + gauge("cpu_usage_pct", "CPU", val("vcpu") + " vCPU")
            + gauge("ram_pct", "Memory", val("ram")) + gauge("disk_pct", "Disk", val("disk"))
            + gauge("volume_pct", "Volume", val("volume")) + '</section>' + charts
            + '<section class="two"><div class="card"><h3>Server</h3><dl class="specs">' + spec("os", "Operating system")
            + spec("cpu", "Processor") + spec("vcpu", "vCPU") + spec("load", "Load, 1 / 5 / 15 min")
            + spec("uptime", "Uptime") + '</dl></div>' + cmds + '</section></main>'
            '<p class="vh" id="say" aria-live="polite"></p>')
    return page(hero + body, DASH_JS)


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


# Take a first sample so the first page view already has CPU and network rates.
stats()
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
