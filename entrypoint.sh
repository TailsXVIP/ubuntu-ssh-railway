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


CSS = """
:root{--field:#2c0b22;--field2:#47133a;--accent:#e95420;--on:#1b0614;--onfield:#fff;--soft:#d9c6d2;
 --bg:#fff;--ink:#1d1a1c;--muted:#655d62;--line:#e4dee2;--track:#ece6ea;
 --mono:ui-monospace,"Ubuntu Mono","SF Mono",SFMono-Regular,Menlo,Consolas,monospace;color-scheme:light}
[data-os=debian]{--field:#33071b;--field2:#560c2e;--accent:#d70a53;--on:#fff}
[data-os=rocky]{--field:#05291f;--field2:#0a4535;--accent:#10b981;--on:#04231a;--soft:#c0d8cf}
[data-os=oracle]{--field:#30100b;--field2:#531d14;--accent:#c74634;--on:#fff;--soft:#dfcac6}
[data-os=linux]{--field:#17191d;--field2:#2b2f36;--accent:#f5c211;--on:#17191d;--soft:#cdd0d6}
[data-theme=dark]{--bg:#121013;--ink:#f3eff1;--muted:#aaa0a6;--line:#322c30;--track:#2d272b;color-scheme:dark}
*{box-sizing:border-box;min-width:0}
body{margin:0;min-height:100vh;background:var(--bg);color:var(--ink);overflow-x:hidden;
 font:16px/1.5 Ubuntu,system-ui,-apple-system,"Segoe UI",Roboto,Helvetica,Arial,sans-serif}
h1,h2,p,dl,dd{margin:0}
.in{max-width:1160px;margin:0 auto;padding:0 max(5vw,18px);position:relative}
.field{background:linear-gradient(160deg,var(--field2),var(--field) 65%);color:var(--onfield);position:relative;overflow:hidden}
.glyph{position:absolute;right:-30px;top:54%;width:min(38vw,520px);transform:translateY(-50%);pointer-events:none}
.glyph path{fill:none;stroke:var(--accent);stroke-width:20;stroke-linecap:square}
.glyph .cur{animation:blink 1.2s steps(1) infinite}
@keyframes blink{50%{opacity:0}}
.top{display:flex;align-items:center;justify-content:space-between;gap:12px;padding-top:18px;padding-bottom:18px}
.brand{display:flex;align-items:center;gap:10px;font-weight:600}
.brand svg{width:34px;height:34px;flex:none}
.nav{display:flex;gap:4px;flex:none}.brand,.nav{white-space:nowrap}
.nav a,.nav button{display:inline-flex;align-items:center;min-height:44px;padding:0 13px;border:0;border-radius:8px;
 background:none;color:inherit;font:inherit;font-size:15px;text-decoration:none;cursor:pointer}
.nav a:hover,.nav button:hover{background:rgba(255,255,255,.13)}
:focus-visible{outline:3px solid var(--accent);outline-offset:3px}
.field :focus-visible{outline-color:#fff}
.hero{padding-top:clamp(26px,5vw,62px);padding-bottom:clamp(34px,6vw,76px)}
.lead{color:var(--soft)}
.addr{font:700 clamp(23px,5.4vw,54px)/1.12 var(--mono);letter-spacing:-.025em;margin:6px 0 28px;overflow-wrap:anywhere}
.term{max-width:760px;border-radius:12px;overflow:hidden;background:#0f0b0e;box-shadow:0 22px 50px rgba(0,0,0,.38)}
.tbar{display:flex;align-items:center;gap:7px;padding:10px 15px;background:#2b2529;color:#cfc6cb;font-size:14px}
.tbar i{width:11px;height:11px;border-radius:50%;background:#6d6268}
.tbar i:first-child{background:var(--accent)}
.tbar span{margin-left:8px;overflow-wrap:anywhere}
.tbody{padding:22px 18px;font:clamp(15px,2vw,19px)/1.5 var(--mono);color:#fff;overflow-wrap:anywhere}
.tbody b{color:#b5a9b0;font-weight:400;user-select:none}
.acts{display:flex;flex-wrap:wrap;gap:10px;margin-top:22px}
.btn{display:inline-flex;align-items:center;justify-content:center;min-height:48px;padding:0 22px;border-radius:10px;
 border:2px solid var(--accent);background:var(--accent);color:var(--on);font:inherit;font-weight:600;
 text-decoration:none;cursor:pointer}
.btn:hover{filter:brightness(1.1)}
.btn.alt{background:none;border-color:rgba(255,255,255,.5);color:#fff}
.btn.alt:hover{background:rgba(255,255,255,.12);filter:none}
.hint{color:var(--soft);font-size:15px;margin-top:18px;max-width:62ch}
main.in{padding-top:clamp(28px,4vw,48px);padding-bottom:36px}
.head{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:6px 16px;margin-bottom:22px}
h2{font-size:26px;line-height:1.2;letter-spacing:-.015em}
.live{display:flex;align-items:center;gap:8px;color:var(--muted);font-size:15px}
.live::before{content:"";width:9px;height:9px;border-radius:50%;background:#16a34a}
.live.off::before{background:#dc2626}
.charts{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:clamp(24px,4vw,52px)}
.k{color:var(--muted);font-size:15px}
.num{font-size:clamp(30px,4.6vw,44px);font-weight:700;line-height:1.15;letter-spacing:-.03em;font-variant-numeric:tabular-nums}
.pair{display:flex;flex-wrap:wrap;gap:0 26px}
.pair .num{font-size:clamp(23px,3.3vw,32px);line-height:1.6}
.pair small{font-size:15px;font-weight:400;letter-spacing:0;color:var(--muted)}
.key{display:inline-block;width:18px;height:0;border-top:3px solid var(--accent);vertical-align:middle;margin-right:7px}
.key.tx{border-top:3px dashed var(--ink)}
.plot{display:block;width:100%;height:130px;margin:10px 0 7px;border-bottom:1px solid var(--line);
 background:repeating-linear-gradient(var(--line) 0 1px,transparent 1px 43px)}
.plot path{fill:none;stroke:var(--accent);stroke-width:2.5;stroke-linejoin:round;vector-effect:non-scaling-stroke}
.plot .area{fill:var(--accent);stroke:none;opacity:.17}
.plot .tx{stroke:var(--ink);stroke-width:2;stroke-dasharray:5 4}
.note{display:flex;justify-content:space-between;flex-wrap:wrap;gap:2px 14px;color:var(--muted);font-size:14px}
.meters{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,230px),1fr));gap:26px clamp(24px,4vw,52px);
 margin:38px 0;padding:30px 0;border:solid var(--line);border-width:1px 0}
.bar{height:12px;border-radius:6px;background:var(--track);margin:10px 0 8px;overflow:hidden}
.bar i{display:block;height:100%;border-radius:6px;background:var(--accent);transition:width .6s}
.specs{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,165px),1fr));gap:20px clamp(24px,4vw,52px)}
.specs dt{color:var(--muted);font-size:15px}
.specs dd{font-weight:600;overflow-wrap:anywhere;font-variant-numeric:tabular-nums}
.gate{min-height:100vh;display:flex;flex-direction:column}
.gate .in{width:100%}
.gate .mid{margin-top:auto;margin-bottom:auto;padding-top:28px;padding-bottom:64px}
.gate h1{font-size:clamp(34px,6vw,54px);line-height:1.05;letter-spacing:-.03em;margin-bottom:12px}
.gate form{max-width:430px;margin-top:30px}
label{display:block;font-weight:600;margin-bottom:8px}
input{width:100%;min-height:52px;padding:0 15px;border:2px solid transparent;border-radius:10px;background:#fff;color:#1d1a1c;font:16px var(--mono)}
.gate .btn{width:100%;margin-top:12px}
.err{background:#fff;color:#a31212;font-weight:600;border-radius:10px;padding:11px 15px;margin-bottom:16px}
@media(max-width:1100px){.field:not(.gate) .glyph{display:none}}
@media(max-width:400px){.nav{gap:0}.nav a,.nav button{padding:0 8px}}
@media(max-width:720px){.charts{grid-template-columns:minmax(0,1fr)}.gate .glyph{width:62vw;top:auto;bottom:-14vw;transform:none}.acts .btn{flex:1 1 180px}}
@media(prefers-reduced-motion:reduce){*{animation:none!important;transition:none!important}}
"""

# Everything is inline: the page makes no third-party requests.
GLYPH = ('<svg class="glyph" viewBox="0 0 240 200" aria-hidden="true">'
         '<path d="M30 40l60 60-60 60"/><path class="cur" d="M120 160h85"/></svg>')
MARK = ('<svg viewBox="0 0 34 34" aria-hidden="true"><rect width="34" height="34" rx="9" fill="var(--accent)"/>'
        '<path d="M9 11l6 6-6 6M18 23h7" fill="none" stroke="var(--on)" stroke-width="3"/></svg>')
BRAND = '<div class="brand">' + MARK + '<span>SSH Access</span></div>'
THEME_BTN = '<button type="button" id="theme">Dark mode</button>'


def page(body, extra_js=""):
    return ('<!doctype html><html lang="en" data-theme="light" data-os="' + OS_THEME + '"><head><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width, initial-scale=1"><title>SSH Access</title>'
            '<script>(function(){var t;try{t=localStorage.getItem("theme")}catch(e){}'
            'document.documentElement.dataset.theme=t||(matchMedia("(prefers-color-scheme: dark)").matches?"dark":"light")})()</script>'
            '<style>' + CSS + '</style></head><body>' + body + '<script>' + extra_js + '</script></body></html>')


def login(error=""):
    e = '<p class="err" role="alert">' + html.escape(error) + '</p>' if error else ''
    return page('<div class="field gate">' + GLYPH + '<header class="in top">' + BRAND + '</header>'
                '<main class="in mid"><h1>Unlock your server</h1>'
                '<p class="lead">See the SSH address and live system stats.</p>'
                '<form method="post">' + e + '<label for="pw">Web password</label>'
                '<input id="pw" type="password" name="password" autocomplete="current-password" required autofocus>'
                '<button class="btn" type="submit">Unlock</button>'
                '<p class="hint">This is the WEB_PASSWORD variable of your service.</p></form></main></div>')


DASH_JS = r"""
var $=function(i){return document.getElementById(i)},root=document.documentElement,N=60,cpu=[],rx=[],tx=[];
function label(){$('theme').textContent=root.dataset.theme==='dark'?'Light mode':'Dark mode'}
$('theme').onclick=function(){root.dataset.theme=root.dataset.theme==='dark'?'light':'dark';
 try{localStorage.setItem('theme',root.dataset.theme)}catch(e){}label()};
label();
function select(){var r=document.createRange();r.selectNodeContents($('cmd'));var s=getSelection();s.removeAllRanges();s.addRange(r)}
function copied(t){$('copy').textContent=t;setTimeout(function(){$('copy').textContent='Copy command'},2000)}
if($('copy'))$('copy').onclick=function(){
 if(!navigator.clipboard){select();copied('Selected, now copy');return}
 navigator.clipboard.writeText($('cmd').textContent).then(function(){copied('Copied')},function(){select();copied('Selected, now copy')})};
function push(a,v){a.push(+v||0);if(a.length>N)a.shift()}
function line(a,max){return a.map(function(v,i){
 return (i?'L':'M')+(600*(N-a.length+i)/(N-1)).toFixed(1)+' '+(126-120*Math.min(1,v/max)).toFixed(1)}).join('')}
function draw(p,a,max){var d=line(a,max);$(p).setAttribute('d',d);
 if($(p+'-area')&&a.length>1)$(p+'-area').setAttribute('d',d+'L600 130L'+(600*(N-a.length)/(N-1)).toFixed(1)+' 130Z')}
function live(ok){$('live').textContent=ok?'Live, updates every 3 seconds':'Connection lost, retrying';$('live').className=ok?'live':'live off'}
async function refresh(){try{var r=await fetch('/api/stats');
 if(r.status===401){location.href='/';return}
 if(!r.ok)throw 0;var d=await r.json();
 document.querySelectorAll('[data-stat]').forEach(function(e){var k=e.dataset.stat;if(k in d&&e.textContent!==String(d[k]))e.textContent=d[k]});
 document.querySelectorAll('[data-bar]').forEach(function(e){var k=e.dataset.bar;if(k in d)e.style.width=d[k]+'%'});
 push(cpu,d.cpu_usage);push(rx,d.net_rx_bps);push(tx,d.net_tx_bps);
 var m=Math.max.apply(null,rx.concat(tx,1024));
 draw('cpu',cpu,100);draw('rx',rx,m);draw('tx',tx,m);live(true)}catch(e){live(false)}}
setTimeout(function(){refresh();setInterval(refresh,3000)},800);
"""


def dashboard():
    s = stats()
    cmd = ssh_cmd()
    link = ssh_link()

    def val(key):
        return '<span data-stat="' + key + '">' + html.escape(str(s.get(key, "-"))) + '</span>'

    def meter(key, label):
        if key not in s:
            return ""
        pct = key + "_pct"
        return ('<div><div class="k">' + label + '</div><div class="num">' + val(pct) + '%</div>'
                '<div class="bar"><i data-bar="' + pct + '" style="width:' + str(s.get(pct, 0)) + '%"></i></div>'
                '<div class="note">' + val(key) + '</div></div>')

    def spec(key, label):
        return '<div><dt>' + label + '</dt><dd>' + val(key) + '</dd></div>' if key in s else ""

    hero = ('<div class="field">' + GLYPH + '<header class="in top">' + BRAND + '<nav class="nav">' + THEME_BTN
            + '<a href="/logout">Log out</a></nav></header><section class="in hero">'
            '<p class="lead">Your server is reachable at</p>'
            '<h1 class="addr" data-stat="ipport">' + html.escape(ipport) + '</h1>')
    if cmd:
        hero += ('<div class="term"><div class="tbar"><i></i><i></i><i></i><span>' + html.escape(user or "root") + ' on '
                 + html.escape(OS_NAME) + '</span></div><div class="tbody"><b>$ </b><span id="cmd">' + html.escape(cmd)
                 + '</span></div></div><div class="acts"><button class="btn" id="copy" type="button">Copy command</button>'
                 '<a class="btn alt" href="' + html.escape(link) + '">Open in Termius</a></div>')
    hero += ('<p class="hint">Hostname endpoint: ' + html.escape(hostport) + '. The SSH password is your SSH_PASSWORD variable, '
             'or the one in the deploy logs if you left it unset.</p></section></div>')

    plot = '<svg class="plot" viewBox="0 0 600 130" preserveAspectRatio="none" aria-hidden="true">'
    body = ('<main class="in"><div class="head"><h2>System right now</h2>'
            '<div class="live" id="live" role="status">Live, updates every 3 seconds</div></div>'
            '<section class="charts"><div><div class="k">CPU usage</div><div class="num">' + val("cpu_usage") + '%</div>'
            + plot + '<path class="area" id="cpu-area"/><path id="cpu"/></svg>'
            '<div class="note"><span>Last 3 minutes</span><span>Scale 0 to 100%</span></div></div>'
            '<div><div class="k">Network</div><div class="pair">'
            '<div class="num"><i class="key"></i>' + val("net_rx_rate") + ' <small>in</small></div>'
            '<div class="num"><i class="key tx"></i>' + val("net_tx_rate") + ' <small>out</small></div></div>'
            + plot + '<path class="area" id="rx-area"/><path id="rx"/><path class="tx" id="tx"/></svg>'
            '<div class="note"><span>Last 3 minutes</span><span>Total ' + val("net_rx") + ' in, ' + val("net_tx") + ' out</span></div></div>'
            '</section><section class="meters">' + meter("ram", "RAM") + meter("disk", "Disk") + meter("volume", "Volume disk")
            + '</section><dl class="specs">' + spec("os", "Operating system") + spec("cpu", "Processor") + spec("vcpu", "vCPU")
            + spec("load", "Load, 1 / 5 / 15 min") + spec("uptime", "Uptime") + '</dl></main>')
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
