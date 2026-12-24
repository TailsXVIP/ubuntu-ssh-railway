#!/bin/sh
set -eu

USER_NAME="${SSH_USER:-root}"
# Fixed SSH port. Railway's TCP proxy forwards to this port; PORT is not
# injected unless the service exposes one, so don't depend on it.
SSH_PORT="${SSH_PORT:-2222}"

# Optional: public address of the Railway TCP proxy that forwards to SSH_PORT.
# Format: HOST:PORT — a hostname or IPv4 address plus a port, e.g.
#   sakura.proxy.rlwy.net:18390   or   203.0.113.10:12345
# If unset, Railway's injected RAILWAY_TCP_PROXY_DOMAIN / RAILWAY_TCP_PROXY_PORT
# are used automatically when a TCP proxy is attached to the service.
SSH_ADDRESS="${SSH_ADDRESS:-}"

die() {
  echo "entrypoint: $*" >&2
  exit 1
}

strip_zeros() {
  # 000 -> 0, 007 -> 7 (POSIX, no bashisms)
  _v="$(printf '%s' "$1" | sed 's/^0*//')"
  printf '%s' "${_v:-0}"
}

# ---- Validate SSH_PASSWORD -------------------------------------------------
[ -n "${SSH_PASSWORD:-}" ] || die "SSH_PASSWORD is required (set it as a Railway variable)"

# ---- Validate SSH_PORT -----------------------------------------------------
case "$SSH_PORT" in
  '' | *[!0-9]*) die "SSH_PORT must be numbers only, got '${SSH_PORT}'" ;;
esac
SSH_PORT="$(( $(strip_zeros "$SSH_PORT") ))"
[ "$SSH_PORT" -ge 1 ] && [ "$SSH_PORT" -le 65535 ] \
  || die "SSH_PORT must be between 1 and 65535, got '${SSH_PORT}'"

# ---- Resolve SSH_ADDRESS from Railway's TCP proxy variables ----------------
if [ -z "$SSH_ADDRESS" ] \
  && [ -n "${RAILWAY_TCP_PROXY_DOMAIN:-}" ] \
  && [ -n "${RAILWAY_TCP_PROXY_PORT:-}" ]; then
  SSH_ADDRESS="${RAILWAY_TCP_PROXY_DOMAIN}:${RAILWAY_TCP_PROXY_PORT}"
  echo "entrypoint: detected Railway TCP proxy ${SSH_ADDRESS}"
fi

# ---- Validate optional SSH_ADDRESS (HOST:PORT) -----------------------------
SSH_HOST=""
SSH_PUBLIC_PORT=""
if [ -n "$SSH_ADDRESS" ]; then
  case "$SSH_ADDRESS" in
    *:*) ;;
    *) die "SSH_ADDRESS must be HOST:PORT (e.g. sakura.proxy.rlwy.net:18390), got '${SSH_ADDRESS}'" ;;
  esac

  SSH_HOST="${SSH_ADDRESS%:*}"
  SSH_PUBLIC_PORT="${SSH_ADDRESS##*:}"
  [ -n "$SSH_HOST" ] \
    || die "SSH_ADDRESS must include a host before ':' (e.g. sakura.proxy.rlwy.net:18390), got '${SSH_ADDRESS}'"

  case "$SSH_PUBLIC_PORT" in
    '' | *[!0-9]*) die "SSH_ADDRESS port must be numbers only, got '${SSH_ADDRESS}'" ;;
  esac
  SSH_PUBLIC_PORT="$(( $(strip_zeros "$SSH_PUBLIC_PORT") ))"
  [ "$SSH_PUBLIC_PORT" -ge 1 ] && [ "$SSH_PUBLIC_PORT" -le 65535 ] \
    || die "SSH_ADDRESS port must be between 1 and 65535, got '${SSH_ADDRESS}'"

  # Decide whether the host is an IPv4 literal (digits and dots only) or a
  # hostname (Railway proxy domains like sakura.proxy.rlwy.net).
  case "$SSH_HOST" in
    *[!0-9.]*)
      # Hostname: lowercase, dot-separated labels, letters/digits/hyphens.
      SSH_HOST="$(printf '%s' "$SSH_HOST" | tr 'A-Z' 'a-z')"
      printf '%s' "$SSH_HOST" | grep -Eq \
        '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$' \
        || die "SSH_ADDRESS has an invalid hostname, got '${SSH_ADDRESS}'"
      [ "${#SSH_HOST}" -le 253 ] \
        || die "SSH_ADDRESS hostname is too long, got '${SSH_ADDRESS}'"
      ;;
    *)
      # IPv4 literal: exactly four octets, each 0-255.
      printf '%s' "$SSH_HOST" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' \
        || die "SSH_ADDRESS must be HOST:PORT (hostname or IPv4, e.g. sakura.proxy.rlwy.net:18390), got '${SSH_ADDRESS}'"

      OLD_IFS="$IFS"
      IFS='.'
      NORMALIZED_IP=""
      for octet in $SSH_HOST; do
        _n="$(strip_zeros "$octet")"
        if [ "$_n" -gt 255 ]; then
          IFS="$OLD_IFS"
          die "SSH_ADDRESS has an invalid IPv4 octet '${octet}' in '${SSH_ADDRESS}'"
        fi
        if [ -z "$NORMALIZED_IP" ]; then
          NORMALIZED_IP="$_n"
        else
          NORMALIZED_IP="${NORMALIZED_IP}.${_n}"
        fi
      done
      IFS="$OLD_IFS"
      SSH_HOST="$NORMALIZED_IP"
      ;;
  esac

  SSH_ADDRESS="${SSH_HOST}:${SSH_PUBLIC_PORT}"
  echo "entrypoint: public endpoint SSH_ADDRESS=${SSH_ADDRESS}"
fi

# ---- Set the password ------------------------------------------------------
if [ "$USER_NAME" = "root" ]; then
  echo "root:${SSH_PASSWORD}" | chpasswd
else
  id -u "$USER_NAME" >/dev/null 2>&1 || useradd -m -s /bin/bash "$USER_NAME"
  echo "${USER_NAME}:${SSH_PASSWORD}" | chpasswd
fi

# ---- Configure sshd --------------------------------------------------------
# Drop-in wins over the defaults because it is included first (00- prefix).
mkdir -p /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/00-railway.conf <<EOF
Port ${SSH_PORT}
PasswordAuthentication yes
PermitRootLogin yes
UsePAM no
PubkeyAuthentication yes
EOF
if [ -f /etc/ssh/sshd_config ] \
  && ! grep -q '^Include /etc/ssh/sshd_config.d' /etc/ssh/sshd_config; then
  sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
fi

ssh-keygen -A

# ---- Print the connection details ------------------------------------------
echo "entrypoint: sshd listening on 0.0.0.0:${SSH_PORT} (user: ${USER_NAME})"
if [ -n "$SSH_ADDRESS" ]; then
  echo "entrypoint: connect with: ssh -p ${SSH_PUBLIC_PORT} ${USER_NAME}@${SSH_HOST}"
else
  echo "entrypoint: attach a TCP proxy to port ${SSH_PORT} or set SSH_ADDRESS=HOST:PORT to print the exact ssh command"
fi

exec /usr/sbin/sshd -D -e -p "${SSH_PORT}"

