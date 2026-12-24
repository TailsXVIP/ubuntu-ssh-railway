#!/bin/sh
# Offline validation tests for entrypoint.sh.
# Runs the entrypoint against stubbed system commands in a temporary root so
# it can be checked without root, sshd, or a real Railway environment.
set -u

REPO_DIR=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

mkdir -p "$TMP/bin" "$TMP/run/sshd" "$TMP/etc/ssh/sshd_config.d"
printf 'Include /etc/ssh/sshd_config.d/*.conf\n' > "$TMP/etc/ssh/sshd_config"

# Stub system commands.
for c in chpasswd useradd ssh-keygen; do
  printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/$c"
done
cat > "$TMP/bin/chpasswd" <<'EOF'
#!/bin/sh
cat > /dev/null
exit 0
EOF
cat > "$TMP/bin/sshd" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$TMP_CALLS"
exit 0
EOF
chmod +x "$TMP/bin/"*

# Point the entrypoint at the temporary root and the stubs.
sed -e "s#/etc/ssh#$TMP/etc/ssh#g" \
    -e "s#/run/sshd#$TMP/run/sshd#g" \
    -e "s#/usr/sbin/sshd#$TMP/bin/sshd#g" \
    "$REPO_DIR/entrypoint.sh" > "$TMP/entrypoint.sh"

PASS=0
FAIL=0
TMP_CALLS="$TMP/calls.log"
export TMP_CALLS

# run_case <ok|fail> <expected-substring> <ENV=VAL>...
run_case() {
  expect=$1
  want=$2
  shift 2
  : > "$TMP_CALLS"
  has_addr=0
  for a in "$@"; do
    case "$a" in
      IP_PORT=* | SSH_ADDRESS=* | RAILWAY_TCP_PROXY_DOMAIN=* | NO_ADDR=1) has_addr=1 ;;
    esac
  done
  [ "$has_addr" -eq 1 ] || set -- "$@" "IP_PORT=127.0.0.1:2222"
  out=$(env -i PATH="$TMP/bin:/usr/bin:/bin" HOME="$HOME" TMP_CALLS="$TMP_CALLS" "$@" sh "$TMP/entrypoint.sh" 2>&1)
  rc=$?

  if [ "$expect" = ok ]; then
    if [ "$rc" -eq 0 ] && { [ -z "$want" ] || printf '%s' "$out" | grep -Fq -- "$want"; }; then
      PASS=$((PASS + 1))
    else
      FAIL=$((FAIL + 1))
      printf 'FAIL (expected ok): %s\nexpected substring: %s\nrc=%s\n%s\n\n' "$*" "$want" "$rc" "$out"
    fi
  else
    if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -Fq -- "$want"; then
      PASS=$((PASS + 1))
    else
      FAIL=$((FAIL + 1))
      printf 'FAIL (expected error): %s\nexpected substring: %s\nrc=%s\n%s\n\n' "$*" "$want" "$rc" "$out"
    fi
  fi
}

# --- accepted values -------------------------------------------------------
run_case ok "ssh -p 18390 root@sakura.proxy.rlwy.net" SSH_PASSWORD=pw IP_PORT=sakura.proxy.rlwy.net:18390
run_case ok "IP_PORT=203.0.113.10:12345" SSH_PASSWORD=pw IP_PORT=203.0.113.10:12345
run_case ok "IP_PORT=example.com:22" SSH_PASSWORD=pw IP_PORT=EXAMPLE.COM.:22
run_case ok "sshd listening on 0.0.0.0:2222" SSH_PASSWORD=pw
run_case ok "" SSH_PASSWORD=pw SSH_PORT=2222
run_case ok "0.0.0.0:22" SSH_PASSWORD=pw SSH_PORT=00022
run_case ok "0.0.0.0:8" SSH_PASSWORD=pw SSH_PORT=08
run_case ok "connect with: ssh -p 18390 root@sakura.proxy.rlwy.net" \
  SSH_PASSWORD=pw SSH_ADDRESS=sakura.proxy.rlwy.net:18390
run_case ok "IP_PORT=example.com:22" SSH_PASSWORD=pw SSH_ADDRESS=EXAMPLE.COM.:22
run_case ok "ssh -p 443 root@my-host.example.com" \
  SSH_PASSWORD=pw SSH_ADDRESS=my-host.example.com:443
run_case ok "IP_PORT=1.2.3.4:22" SSH_PASSWORD=pw SSH_ADDRESS=1.2.3.4:022
run_case ok "IP_PORT=255.255.255.254:65535" \
  SSH_PASSWORD=pw SSH_ADDRESS=255.255.255.254:65535
run_case ok "IP_PORT=203.0.113.10:12345" \
  SSH_PASSWORD=pw SSH_ADDRESS=203.0.113.10:12345
run_case ok "detected Railway TCP proxy sakura.proxy.rlwy.net:18390" \
  SSH_PASSWORD=pw RAILWAY_TCP_PROXY_DOMAIN=sakura.proxy.rlwy.net RAILWAY_TCP_PROXY_PORT=18390
run_case ok "ssh -p 18390 deploy@example.com" \
  SSH_PASSWORD=pw SSH_USER=deploy SSH_ADDRESS=example.com:18390

# --- rejected values -------------------------------------------------------
run_case fail "IP_PORT is required" SSH_PASSWORD=pw NO_ADDR=1
run_case fail "IP_PORT must be HOST:PORT" SSH_PASSWORD=pw IP_PORT=1.2.3.4
run_case fail "invalid IPv4 octet" SSH_PASSWORD=pw IP_PORT=999.1.1.1:22
run_case fail "IP_PORT port must be between 1 and 65535" SSH_PASSWORD=pw IP_PORT=host:0
run_case fail "SSH_PASSWORD is required"
run_case fail "SSH_USER must be a valid username" SSH_PASSWORD=pw SSH_USER='bad user'
run_case fail "SSH_USER must be a valid username" SSH_PASSWORD=pw SSH_USER='ro:ot'
run_case fail "SSH_USER is too long" SSH_PASSWORD=pw SSH_USER=abcdefghijklmnopqrstuvwxyz0123456
run_case fail "SSH_PORT must be between 1 and 65535" SSH_PASSWORD=pw SSH_PORT=0
run_case fail "SSH_PORT must be between 1 and 65535" SSH_PASSWORD=pw SSH_PORT=65536
run_case fail "SSH_PORT must be numbers only" SSH_PASSWORD=pw SSH_PORT=abc
run_case fail "IP_PORT must be HOST:PORT" SSH_PASSWORD=pw SSH_ADDRESS=1.2.3.4
run_case fail "invalid IPv4 octet" SSH_PASSWORD=pw SSH_ADDRESS=999.1.1.1:22
run_case fail "IP_PORT port must be between 1 and 65535" SSH_PASSWORD=pw SSH_ADDRESS=host:0
run_case fail "IP_PORT port must be between 1 and 65535" SSH_PASSWORD=pw SSH_ADDRESS=host:65536
run_case fail "IP_PORT port must be numbers only" SSH_PASSWORD=pw SSH_ADDRESS=host:abc
run_case fail "must include a host before ':'" SSH_PASSWORD=pw SSH_ADDRESS=:2222
run_case fail "IP_PORT port must be numbers only" SSH_PASSWORD=pw SSH_ADDRESS=host:
run_case fail "invalid hostname" SSH_PASSWORD=pw SSH_ADDRESS='ssh://host:22'
run_case fail "invalid hostname" SSH_PASSWORD=pw SSH_ADDRESS=bad_host.com:2222
run_case fail "must not contain whitespace" SSH_PASSWORD=pw SSH_ADDRESS=' sakura.proxy.rlwy.net:18390'
run_case fail "must be a connectable address" SSH_PASSWORD=pw SSH_ADDRESS=0.0.0.0:22
run_case fail "must be a connectable address" SSH_PASSWORD=pw SSH_ADDRESS=255.255.255.255:22
run_case fail "invalid hostname" SSH_PASSWORD=pw SSH_ADDRESS=1.2.3.4:22:33

# --- sshd invocation -------------------------------------------------------
run_case ok "" SSH_PASSWORD=pw SSH_ADDRESS=example.com:18390
if grep -q -- '-D -e -p 2222' "$TMP_CALLS" \
  && grep -q '^Port 2222$' "$TMP/etc/ssh/sshd_config.d/00-railway.conf" \
  && grep -q '^PermitRootLogin yes$' "$TMP/etc/ssh/sshd_config.d/00-railway.conf"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  printf 'FAIL: sshd invocation/config not as expected\n%s\n' "$(cat "$TMP_CALLS")"
fi

printf 'passed: %s, failed: %s\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
