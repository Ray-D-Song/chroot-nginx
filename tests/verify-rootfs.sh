#!/usr/bin/env bash
set -euo pipefail

ROOTFS="${1:?usage: verify-rootfs.sh <rootfs>}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/versions.env"

[[ -x "$ROOTFS/usr/sbin/nginx" ]]
[[ -f "$ROOTFS/etc/nginx/mime.types" ]]
[[ -d "$ROOTFS/etc/nginx/conf.d" && -d "$ROOTFS/etc/nginx/certs" ]]
[[ -d "$ROOTFS/var/www/html" && -d "$ROOTFS/var/log/nginx" ]]
actual="$(chroot "$ROOTFS" dpkg-query -W -f='${Version}' nginx)"
[[ "$actual" == "$NGINX_PACKAGE_VERSION" ]] || { echo "expected $NGINX_PACKAGE_VERSION, got $actual" >&2; exit 1; }
# The Debian revision is not part of the binary's own version string.
upstream="${NGINX_PACKAGE_VERSION%%-*}"
chroot "$ROOTFS" /usr/sbin/nginx -v 2>&1 | grep -Fq "nginx/$upstream"
# TLS is a first-class use case here, so fail the build if the package was
# somehow assembled without it.
chroot "$ROOTFS" /usr/sbin/nginx -V 2>&1 | grep -Fq -- --with-http_ssl_module
echo 'rootfs verification passed'
