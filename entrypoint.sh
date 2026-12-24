#!/bin/sh
set -eu

USER_NAME="${SSH_USER:-root}"
# Fixed SSH port. Railway's TCP proxy forwards to this port; PORT is not
# injected unless the service exposes one, so don't depend on it.
SSH_PORT="${SSH_PORT:-2222}"

# Optional: public address of the Railway TCP proxy that forwards to SSH_PORT.
# Format: IP:PORT, digits and dots only — e.g. 203.0.113.10:12345
# Accepts up to 3 digits per IPv4 octet (leading zeros are allowed).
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

# ---- Validate optional SSH_ADDRESS (IP:PORT) --------------------------------
SSH_IP=""
SSH_PUBLIC_PORT=""
if [ -n "$SSH_ADDRESS" ]; then
  printf '%s' "$SSH_ADDRESS" | grep -Eq \
    '^([0-9]{1,3}\.){3}[0-9]{1,3}:[0-9]{1,5}$' \
    || die "SSH_ADDRESS must be IP:PORT using numbers only (e.g. 203.0.113.10:12345), got '${SSH_ADDRESS}'"

  SSH_IP="${SSH_ADDRESS%:*}"
  SSH_PUBLIC_PORT="${SSH_ADDRESS##*:}"

  OLD_IFS="$IFS"
  IFS='.'
  NORMALIZED_IP=""
  for octet in $SSH_IP; do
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
  SSH_IP="$NORMALIZED_IP"

  SSH_PUBLIC_PORT="$(( $(strip_zeros "$SSH_PUBLIC_PORT") ))"
  [ "$SSH_PUBLIC_PORT" -ge 1 ] && [ "$SSH_PUBLIC_PORT" -le 65535 ] \
    || die "SSH_ADDRESS port must be between 1 and 65535, got '${SSH_ADDRESS}'"

  SSH_ADDRESS="${SSH_IP}:${SSH_PUBLIC_PORT}"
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
  echo "entrypoint: connect with: ssh -p ${SSH_PUBLIC_PORT} ${USER_NAME}@${SSH_IP}"
else
  echo "entrypoint: set SSH_ADDRESS=IP:PORT (Railway TCP proxy) to print the exact ssh command"
fi

exec /usr/sbin/sshd -D -e -p "${SSH_PORT}"

