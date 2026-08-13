#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/versions.env"
BUILD_DIR="${BUILD_DIR:-$ROOT_DIR/build}"
ROOTFS="$BUILD_DIR/rootfs"

[[ "$(uname -m)" == "x86_64" ]] || { echo 'only amd64 hosts are supported' >&2; exit 1; }
[[ $EUID -eq 0 ]] || { echo 'run build-rootfs.sh with sudo' >&2; exit 1; }
command -v debootstrap >/dev/null || { echo 'debootstrap is required' >&2; exit 1; }

rm -rf "$ROOTFS"
mkdir -p "$ROOTFS"
debootstrap --arch=amd64 --variant=minbase "$DEBIAN_SUITE" "$ROOTFS" "$DEBIAN_MIRROR"

# A minbase rootfs has no CA bundle. Install it from the Debian mirror before
# adding the HTTPS-only nginx.org repository, otherwise apt cannot verify it.
chroot "$ROOTFS" /bin/bash -ec '
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y --no-install-recommends ca-certificates
  rm -rf /var/lib/apt/lists/* /var/cache/apt/*
'

install -d -m 0755 "$ROOTFS/usr/share/keyrings"
curl -fsSL "$NGINX_APT_KEY" | gpg --dearmor > "$ROOTFS/usr/share/keyrings/nginx-archive-keyring.gpg"
chmod 0644 "$ROOTFS/usr/share/keyrings/nginx-archive-keyring.gpg"
cat > "$ROOTFS/etc/apt/sources.list.d/nginx.list" <<EOF
deb [signed-by=/usr/share/keyrings/nginx-archive-keyring.gpg] $NGINX_APT_REPOSITORY $DEBIAN_SUITE nginx
EOF

cat > "$ROOTFS/usr/sbin/policy-rc.d" <<'EOF'
#!/bin/sh
exit 101
EOF
chmod 0755 "$ROOTFS/usr/sbin/policy-rc.d"

chroot "$ROOTFS" /bin/bash -ec '
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y --no-install-recommends nginx="'"$NGINX_PACKAGE_VERSION"'"
  rm -rf /var/lib/apt/lists/* /var/cache/apt/* /tmp/* /var/tmp/*
  rm -rf /var/log/nginx/*
  rm -f /usr/sbin/policy-rc.d /etc/machine-id
'

actual_version="$(chroot "$ROOTFS" dpkg-query -W -f='${Version}' nginx)"
[[ "$actual_version" == "$NGINX_PACKAGE_VERSION" ]] || { echo "nginx version mismatch: $actual_version" >&2; exit 1; }
cat > "$ROOTFS/etc/chroot-nginx-build.env" <<EOF
NGINX_PACKAGE_VERSION=$actual_version
EOF
# The packaged conf.d/default.conf is hidden once the host configuration
# directory is bind mounted over it, and the installer seeds its own site
# instead. Drop it so it cannot be mistaken for the active configuration.
rm -f "$ROOTFS/etc/nginx/conf.d/default.conf"
install -d -m 0755 "$ROOTFS/etc/nginx/conf.d" "$ROOTFS/etc/nginx/certs" \
  "$ROOTFS/var/www/html" "$ROOTFS/var/log/nginx" "$ROOTFS/var/cache/nginx"
echo "rootfs ready: $ROOTFS"
