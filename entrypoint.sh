#!/bin/sh
set -eu

USER_NAME="${SSH_USER:-root}"
# Fixed SSH port. Railway's TCP proxy forwards to this port; PORT is not
# injected unless the service exposes one, so don't depend on it.
SSH_PORT="${SSH_PORT:-2222}"

if [ -z "${SSH_PASSWORD:-}" ]; then
  echo "SSH_PASSWORD is required (set it as a Railway variable)" >&2
  exit 1
fi

# root: set the password directly. Any other user: create then set password.
if [ "$USER_NAME" = "root" ]; then
  echo "root:${SSH_PASSWORD}" | chpasswd
else
  id -u "$USER_NAME" >/dev/null 2>&1 || useradd -m -s /bin/bash "$USER_NAME"
  echo "${USER_NAME}:${SSH_PASSWORD}" | chpasswd
fi

# Allow password auth + root, and listen on Railway's injected $PORT.
sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication yes/' /etc/ssh/sshd_config
sed -i 's/^#*PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config
sed -i 's/^#*UsePAM.*/UsePAM no/' /etc/ssh/sshd_config
echo "Port ${SSH_PORT}" > /etc/ssh/sshd_config.d/00-port.conf
ssh-keygen -A

exec /usr/sbin/sshd -D -e -p "${SSH_PORT}"

