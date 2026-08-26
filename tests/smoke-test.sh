#!/usr/bin/env bash
set -euo pipefail

BUNDLE="${1:?usage: smoke-test.sh <bundle.tar.gz>}"
TEST_ID="${2:-${GITHUB_RUN_ID:-local}-${RANDOM}}"
WORK_DIR="$(mktemp -d /tmp/chroot-nginx-test.XXXXXX)"
PREFIX="/opt/chroot-nginx-test-$TEST_ID"
CONF_DIR="/etc/chroot-nginx-test-$TEST_ID/conf.d"
CERTS_DIR="/etc/chroot-nginx-test-$TEST_ID/certs"
WWW_DIR="/var/lib/chroot-nginx-test-$TEST_ID/www"
LOG_DIR="/var/log/chroot-nginx-test-$TEST_ID"
SERVICE="chroot-nginx-test-$TEST_ID"
HTTP_PORT="$(( 20000 + RANDOM % 10000 ))"
EXTRA_PORT="$(( 30000 + RANDOM % 10000 ))"
TLS_PORT="$(( 40000 + RANDOM % 10000 ))"
PACKAGE_DIR=''

uninstall() {
  "$PACKAGE_DIR/uninstall.sh" --prefix "$PREFIX" --conf-dir "$CONF_DIR" --certs-dir "$CERTS_DIR" \
    --www-dir "$WWW_DIR" --log-dir "$LOG_DIR" --service-name "$SERVICE" "$@"
}
cleanup() {
  if [[ -n "$PACKAGE_DIR" && -x "$PACKAGE_DIR/uninstall.sh" ]]; then uninstall --purge-data || true; fi
  rm -rf "$PREFIX" "$LOG_DIR" "$(dirname "$CONF_DIR")" "$(dirname "$WWW_DIR")" "$WORK_DIR"
}
trap cleanup EXIT

[[ $EUID -eq 0 ]] || { echo 'smoke test requires root' >&2; exit 1; }
tar -xzf "$BUNDLE" -C "$WORK_DIR"
PACKAGE_DIR="$(find "$WORK_DIR" -mindepth 1 -maxdepth 1 -type d -print -quit)"
[[ -n "$PACKAGE_DIR" ]] || { echo 'bundle root directory missing' >&2; exit 1; }
"$PACKAGE_DIR/install.sh" --prefix "$PREFIX" --conf-dir "$CONF_DIR" --certs-dir "$CERTS_DIR" \
  --www-dir "$WWW_DIR" --log-dir "$LOG_DIR" --service-name "$SERVICE" --http-port "$HTTP_PORT"
systemctl is-active --quiet "$SERVICE"
grep -Fxq 'worker_shutdown_timeout 3s;' "$PREFIX/rootfs/etc/nginx/nginx.conf" || {
  echo 'nginx graceful shutdown timeout is not 3 seconds' >&2
  exit 1
}

# The rootfs carries no HTTP client, so speak HTTP over bash's own socket
# redirection instead of depending on curl being present on the host.
http_get() {
  local port="$1" path="$2"
  exec 3<>"/dev/tcp/127.0.0.1/$port"
  printf 'GET %s HTTP/1.0\r\nHost: localhost\r\nConnection: close\r\n\r\n' "$path" >&3
  cat <&3
  exec 3<&-
}
wait_for_http() {
  local port="$1" path="${2:-/}"
  for _ in $(seq 1 30); do
    if http_get "$port" "$path" 2>/dev/null | grep -q '^HTTP/1.[01] 200'; then return 0; fi
    sleep 1
  done
  echo "nginx did not answer 200 for $path on port $port" >&2
  dump_diagnostics
  return 1
}
dump_diagnostics() {
  {
    echo '--- systemctl status ---'
    systemctl status "$SERVICE" --no-pager 2>&1 | head -20
    echo '--- journal ---'
    journalctl -u "$SERVICE" --no-pager -n 30 2>&1
    echo '--- error log ---'
    tail -20 "$LOG_DIR/error.log" 2>&1
  } >&2
}

wait_for_http "$HTTP_PORT"
http_get "$HTTP_PORT" / | grep -Fq 'Welcome to nginx'
# Workers must have dropped out of root while the master kept it to bind ports.
# systemd 219 on CentOS 7 has no `show --value`, so parse the property by hand.
main_pid="$(systemctl show -p MainPID "$SERVICE" | cut -d= -f2)"
[[ "$main_pid" =~ ^[0-9]+$ && "$main_pid" != 0 ]] || { echo 'service has no main process' >&2; exit 1; }
[[ "$(ps -o uid= -p "$main_pid" | tr -d ' ')" == 0 ]] || { echo 'nginx master is not root' >&2; exit 1; }
worker_uids="$(ps -o uid= --ppid "$main_pid" | tr -d ' ' | sort -u)"
[[ -n "$worker_uids" ]] || { echo 'nginx master has no workers' >&2; exit 1; }
! grep -qx 0 <<<"$worker_uids" || { echo 'nginx workers still run as root' >&2; exit 1; }
[[ -s "$LOG_DIR/access.log" ]] || { echo 'access log was not written to the host log directory' >&2; exit 1; }

# A reload must pick up new host-side configuration.
cat > "$CONF_DIR/ci.conf" <<EOF
server {
    listen $EXTRA_PORT;
    server_name _;

    location = /ci {
        default_type text/plain;
        return 200 'ci-ok';
    }
}
EOF
systemctl reload "$SERVICE"
wait_for_http "$EXTRA_PORT" /ci
http_get "$EXTRA_PORT" /ci | grep -Fq 'ci-ok'

# A broken configuration must be rejected by the gate that ExecReload runs
# before it signals the master.
config_test() {
  "$PREFIX/bin/chroot-nginx-run" --test --rootfs "$PREFIX/rootfs" --conf-dir "$CONF_DIR" \
    --certs-dir "$CERTS_DIR" --www-dir "$WWW_DIR" --log-dir "$LOG_DIR"
}
printf 'this is not valid nginx configuration\n' > "$CONF_DIR/broken.conf"
if config_test >/dev/null 2>&1; then
  echo 'the configuration test accepted an invalid configuration' >&2
  exit 1
fi
rm -f "$CONF_DIR/broken.conf"
config_test >/dev/null
# The test must not have disturbed the running master or leaked its mounts.
systemctl is-active --quiet "$SERVICE"
http_get "$EXTRA_PORT" /ci | grep -Fq 'ci-ok'
! mountpoint -q "$PREFIX/rootfs/etc/nginx/conf.d" 2>/dev/null || { echo 'configuration test leaked a mount into the host namespace' >&2; exit 1; }

# TLS terminates against certificates that live on the host.
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj '/CN=localhost' \
  -keyout "$CERTS_DIR/privkey.pem" -out "$CERTS_DIR/fullchain.pem" >/dev/null 2>&1
chmod 0600 "$CERTS_DIR/privkey.pem"
cat > "$CONF_DIR/ci-tls.conf" <<EOF
server {
    listen              $TLS_PORT ssl;
    server_name         localhost;
    ssl_certificate     /etc/nginx/certs/fullchain.pem;
    ssl_certificate_key /etc/nginx/certs/privkey.pem;

    root  /var/www/html;
    index index.html index.htm;
}
EOF
systemctl reload "$SERVICE"
for attempt in $(seq 1 30); do
  tls_response="$(printf 'GET / HTTP/1.0\r\nHost: localhost\r\n\r\n' \
    | timeout 10 openssl s_client -connect "127.0.0.1:$TLS_PORT" -quiet 2>/dev/null || true)"
  if grep -Fq 'Welcome to nginx' <<<"$tls_response"; then break; fi
  [[ "$attempt" -lt 30 ]] || { echo 'TLS endpoint never served the site' >&2; dump_diagnostics; exit 1; }
  sleep 1
done

systemctl restart "$SERVICE"
wait_for_http "$HTTP_PORT"
http_get "$EXTRA_PORT" /ci | grep -Fq 'ci-ok'

uninstall
[[ -f "$CONF_DIR/ci.conf" ]] || { echo 'uninstall unexpectedly removed site configuration' >&2; exit 1; }
[[ -f "$CERTS_DIR/privkey.pem" ]] || { echo 'uninstall unexpectedly removed certificates' >&2; exit 1; }
[[ -f "$WWW_DIR/index.html" ]] || { echo 'uninstall unexpectedly removed site content' >&2; exit 1; }
uninstall --purge-data
[[ ! -e "$CONF_DIR" && ! -e "$CERTS_DIR" && ! -e "$WWW_DIR" && ! -e "$LOG_DIR" ]] || { echo 'purge-data left files behind' >&2; exit 1; }
echo 'chroot-nginx smoke test passed'
