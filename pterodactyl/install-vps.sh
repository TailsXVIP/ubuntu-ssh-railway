#!/usr/bin/env bash
# Pterodactyl (Panel + Wings) installer wrapper for a real KVM VPS.
# Refuses to run in containers (no systemd) and then launches the official
# Pterodactyl installer.
set -euo pipefail

die() { echo "pterodactyl: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run as root (sudo bash install-vps.sh)"

# ---- Require systemd as PID 1 (a real KVM VPS) ----------------------------
PID1="$(ps -p 1 -o comm= 2>/dev/null || true)"
if [ "$PID1" != "systemd" ] || [ ! -d /run/systemd/system ]; then
  echo "pterodactyl: systemd is not running as PID 1 (PID 1 = ${PID1:-unknown})." >&2
  echo "" >&2
  echo "Pterodactyl Panel needs systemd to run nginx, php-fpm, MariaDB and redis." >&2
  echo "This machine looks like a container (Docker / Railway / LXC), so installing" >&2
  echo "the panel here will fail at the panel step." >&2
  echo "" >&2
  echo "Use a KVM VPS with Ubuntu 24.04 / Debian 12 / Rocky 9 instead." >&2
  exit 1
fi

# ---- Distribution support --------------------------------------------------
if [ -r /etc/os-release ]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  echo "pterodactyl: detected ${PRETTY_NAME:-unknown}"
fi

if [ -d /var/www/pterodactyl ]; then
  echo "pterodactyl: /var/www/pterodactyl already exists - the official installer only supports a fresh install." >&2
  echo "pterodactyl: remove the old panel first (or use its uninstall option)." >&2
  exit 1
fi

# ---- Prerequisites --------------------------------------------------------
if ! command -v curl >/dev/null 2>&1; then
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update
    apt-get install -y --no-install-recommends curl
  elif command -v dnf >/dev/null 2>&1; then
    dnf -y install curl
  elif command -v yum >/dev/null 2>&1; then
    yum -y install curl
  else
    die "curl is missing and no package manager was found"
  fi
fi

echo "pterodactyl: downloading the official installer..."
curl -fsSL \
  https://raw.githubusercontent.com/pterodactyl-installer/pterodactyl-installer/master/install.sh \
  -o /tmp/pterodactyl-install.sh

echo ""
echo "pterodactyl: starting the official installer."
echo "  - choose [0] Install the panel, or [2] Install both (panel + wings)"
echo "  - have your panel/node domains pointing to this VPS IP first"
echo ""
exec bash /tmp/pterodactyl-install.sh
