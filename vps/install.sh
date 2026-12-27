#!/bin/sh
# Ubuntu/Debian/Rocky/Oracle VPS SSH installer.
# Sets up openssh-server, a login user + password, and starts sshd.
# Works on a plain VPS (and on a VPS that also runs Pterodactyl, since this
# only configures the host's own sshd).
#
# Run as root:
#   SSH_USER=root SSH_PASSWORD='your-password' sh install.sh
# If SSH_PASSWORD is unset, a random one is generated and printed.

set -eu

[ "$(id -u)" -eq 0 ] || { echo "run as root (sudo sh install.sh)" >&2; exit 1; }

SSH_USER="${SSH_USER:-root}"
SSH_PORT="${SSH_PORT:-22}"
SSH_PASSWORD="${SSH_PASSWORD:-}"
SSH_ADDRESS="${SSH_ADDRESS:-}"

die() { echo "install: $*" >&2; exit 1; }

case "$SSH_USER" in
  '' | *[!a-zA-Z0-9_.-]*) die "SSH_USER must be a valid username, got '$SSH_USER'" ;;
esac
[ "${#SSH_USER}" -le 32 ] || die "SSH_USER is too long"

case "$SSH_PORT" in
  '' | *[!0-9]*) die "SSH_PORT must be numbers only, got '$SSH_PORT'" ;;
esac
[ "$SSH_PORT" -ge 1 ] && [ "$SSH_PORT" -le 65535 ] \
  || die "SSH_PORT must be between 1 and 65535, got '$SSH_PORT'"

# ---- Warn if this session is on a port we are changing ---------------------
if [ -n "${SSH_CONNECTION:-}" ]; then
  cur_port="$(printf '%s' "$SSH_CONNECTION" | awk '{print $4}')"
  if [ -n "$cur_port" ] && [ "$cur_port" != "$SSH_PORT" ]; then
    echo "install: warning: this session is on port ${cur_port}; switching sshd to ${SSH_PORT} may disconnect you."
  fi
fi

# ---- Pterodactyl Wings/Node detection --------------------------------------
PTERO_WINGS_PORTS=""
if command -v wings >/dev/null 2>&1 || [ -f /etc/pterodactyl/config.yml ] || [ -d /etc/pterodactyl ]; then
  echo "install: Pterodactyl Wings/Node detected - keeping it untouched"
  PTERO_WINGS_PORTS="2022 8080"
  if [ -f /etc/pterodactyl/config.yml ]; then
    for p in $(grep -oE 'port:[[:space:]]*[0-9]+' /etc/pterodactyl/config.yml | grep -oE '[0-9]+'); do
      case " $PTERO_WINGS_PORTS " in *" $p "*) ;; *) PTERO_WINGS_PORTS="$PTERO_WINGS_PORTS $p" ;; esac
    done
  fi
  for p in $PTERO_WINGS_PORTS; do
    if [ "$p" = "$SSH_PORT" ]; then
      die "SSH_PORT ${SSH_PORT} is already used by Pterodactyl Wings (SFTP/API). Pick another port, e.g. SSH_PORT=2222"
    fi
  done
fi

# ---- Install packages ------------------------------------------------------
if command -v apt-get >/dev/null 2>&1; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y --no-install-recommends openssh-server passwd ca-certificates curl
elif command -v dnf >/dev/null 2>&1; then
  dnf -y install openssh-server passwd ca-certificates
  command -v curl >/dev/null 2>&1 || dnf -y install curl
elif command -v yum >/dev/null 2>&1; then
  yum -y install openssh-server passwd ca-certificates
  command -v curl >/dev/null 2>&1 || yum -y install curl
else
  die "unsupported system: no apt-get, dnf or yum"
fi

# ---- Password --------------------------------------------------------------
if [ -z "$SSH_PASSWORD" ]; then
  SSH_PASSWORD="$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  echo "install: generated SSH password: $SSH_PASSWORD"
fi

if [ "$SSH_USER" != "root" ]; then
  id -u "$SSH_USER" >/dev/null 2>&1 || useradd -m -s /bin/bash "$SSH_USER"
fi
printf '%s:%s\n' "$SSH_USER" "$SSH_PASSWORD" | chpasswd

# ---- sshd config -----------------------------------------------------------
PERMIT_ROOT_LOGIN="no"
[ "$SSH_USER" = "root" ] && PERMIT_ROOT_LOGIN="yes"

mkdir -p /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/00-ssh-install.conf <<EOF
Port ${SSH_PORT}
PasswordAuthentication yes
PermitRootLogin ${PERMIT_ROOT_LOGIN}
PubkeyAuthentication yes
EOF

if [ -f /etc/ssh/sshd_config ] && [ ! -f /etc/ssh/sshd_config.bak ]; then
  cp -p /etc/ssh/sshd_config /etc/ssh/sshd_config.bak
fi
if [ -f /etc/ssh/sshd_config ] \
  && ! grep -q '^Include /etc/ssh/sshd_config.d' /etc/ssh/sshd_config; then
  sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
fi

ssh-keygen -A >/dev/null 2>&1 || true

# Validate the configuration before touching a running sshd.
SSHD_BIN="$(command -v sshd 2>/dev/null || true)"
[ -n "$SSHD_BIN" ] || SSHD_BIN=/usr/sbin/sshd
if [ -x "$SSHD_BIN" ]; then
  "$SSHD_BIN" -t || die "sshd config test failed; not restarting sshd"
  echo "install: sshd config test OK"
fi

# ---- Firewall --------------------------------------------------------------
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
  ufw allow "${SSH_PORT}/tcp" >/dev/null 2>&1 || true
fi
if command -v firewall-cmd >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port="${SSH_PORT}/tcp" >/dev/null 2>&1 || true
  firewall-cmd --reload >/dev/null 2>&1 || true
fi

# ---- Start ----------------------------------------------------------------
# A container may have the systemctl binary but no systemd as PID 1, which
# makes every systemctl call fail. Only use systemd when it is really running.
if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; then
  systemctl enable ssh >/dev/null 2>&1 || systemctl enable sshd >/dev/null 2>&1 || true
  systemctl restart ssh >/dev/null 2>&1 || systemctl restart sshd >/dev/null 2>&1 || true
  echo "install: sshd restarted via systemd"
else
  echo "install: systemd is not running (container?) - starting sshd directly"
  if command -v ss >/dev/null 2>&1 && ss -ltn 2>/dev/null | grep -qE "[:.]${SSH_PORT}[[:space:]]"; then
    die "SSH_PORT ${SSH_PORT} is already in use; choose another SSH_PORT"
  else
    /usr/sbin/sshd -p "$SSH_PORT" || die "could not start sshd"
  fi
fi

# ---- Report ----------------------------------------------------------------
if [ -z "$SSH_ADDRESS" ]; then
  SSH_ADDRESS="$(hostname -I 2>/dev/null | awk '{print $1}')"
fi
[ -n "$SSH_ADDRESS" ] || SSH_ADDRESS="your-server-ip"

echo "install: sshd listening on port ${SSH_PORT} (user: ${SSH_USER})"
echo "connect: ssh -p ${SSH_PORT} ${SSH_USER}@${SSH_ADDRESS}"
if [ -n "$PTERO_WINGS_PORTS" ]; then
  echo "install: Pterodactyl Wings/Node was left unchanged (its ports:${PTERO_WINGS_PORTS})"
fi
