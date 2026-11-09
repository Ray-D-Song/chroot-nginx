#!/usr/bin/env bash
set -euo pipefail

PREFIX=/opt/chroot-nginx
CONF_DIR=/etc/chroot-nginx/conf.d
CERTS_DIR=/etc/chroot-nginx/certs
WWW_DIR=/var/lib/chroot-nginx/www
LOG_DIR=/var/log/chroot-nginx
SERVICE_NAME=chroot-nginx
PURGE_DATA=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --prefix|--conf-dir|--certs-dir|--www-dir|--log-dir|--service-name)
      key="$1"; shift; [[ $# -gt 0 ]] || exit 2
      case "$key" in
        --prefix) PREFIX="$1" ;;
        --conf-dir) CONF_DIR="$1" ;;
        --certs-dir) CERTS_DIR="$1" ;;
        --www-dir) WWW_DIR="$1" ;;
        --log-dir) LOG_DIR="$1" ;;
        --service-name) SERVICE_NAME="$1" ;;
      esac
      shift ;;
    --purge-data) PURGE_DATA=true; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[[ $EUID -eq 0 ]] || { echo 'run uninstall.sh with sudo or as root' >&2; exit 1; }
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/install-layout.sh"
layout_component=nginx
layout_check_paths
if [[ -e "$(layout_record_path)" || -L "$(layout_record_path)" ]]; then
  layout_validate_uninstall
else
[[ "$PREFIX" == /opt/* && "$PREFIX" != /opt ]] || { echo 'refusing unsafe prefix' >&2; exit 2; }
[[ "$CONF_DIR" == /etc/* && "$CONF_DIR" != /etc ]] || { echo 'refusing unsafe configuration directory' >&2; exit 2; }
[[ "$CERTS_DIR" == /etc/* && "$CERTS_DIR" != /etc ]] || { echo 'refusing unsafe certificate directory' >&2; exit 2; }
[[ "$WWW_DIR" == /var/lib/* && "$WWW_DIR" != /var/lib ]] || { echo 'refusing unsafe content directory' >&2; exit 2; }
[[ "$LOG_DIR" == /var/log/* && "$LOG_DIR" != /var/log ]] || { echo 'refusing unsafe log directory' >&2; exit 2; }

fi
layout_check_service
if systemctl is-active --quiet "$SERVICE_NAME"; then systemctl stop "$SERVICE_NAME"; fi
layout_check_mounts
systemctl disable "$SERVICE_NAME" 2>/dev/null || true
rm -f "/etc/systemd/system/$SERVICE_NAME.service"
systemctl daemon-reload
rm -rf "$PREFIX"
if [[ "$PURGE_DATA" == true ]]; then
  rm -rf "$CONF_DIR" "$CERTS_DIR" "$WWW_DIR" "$LOG_DIR"
  rm -f -- "$(layout_record_path)"
  echo "Removed service, rootfs, configuration, certificates, content, and logs."
else
  echo "Removed service and rootfs. Configuration, certificates, content, and logs were retained for a future reinstall."
fi
