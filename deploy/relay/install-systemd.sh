#!/usr/bin/env bash
set -euo pipefail

# Deploy rustdesk-server (hbbs + hbbr) natively via systemd on a lightweight Linux VPS.
# Usage:
#   sudo bash install-systemd.sh <SERVER_HOST> [ZIP_PATH]
# Example:
#   sudo bash install-systemd.sh 203.0.113.10 /tmp/rustdesk-server-linux-amd64.zip

if [[ $EUID -ne 0 ]]; then
  echo "Please run as root (e.g., sudo bash install-systemd.sh <SERVER_HOST> [ZIP_PATH])." >&2
  exit 1
fi

SERVER_HOST="${1:-}"
ZIP_PATH="${2:-/tmp/rustdesk-server-linux-amd64.zip}"
RELAY_PORT="${RUSTDESK_RELAY_PORT:-21117}"
ALWAYS_USE_RELAY="${ALWAYS_USE_RELAY:-N}"
INSTALL_DIR="/opt/rustdesk-relay"

if [[ -z "$SERVER_HOST" ]]; then
  echo "Usage: sudo bash install-systemd.sh <SERVER_HOST> [ZIP_PATH]" >&2
  exit 1
fi

if [[ ! -f "$ZIP_PATH" ]]; then
  echo "Archive not found: $ZIP_PATH" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

if command -v unzip >/dev/null 2>&1; then
  unzip -q "$ZIP_PATH" -d "$TMP_DIR"
elif command -v python3 >/dev/null 2>&1; then
  python3 -m zipfile -e "$ZIP_PATH" "$TMP_DIR"
else
  echo "Either unzip or python3 is required to extract $ZIP_PATH." >&2
  exit 1
fi

HBBS_BIN="$(find "$TMP_DIR" -type f -name hbbs | head -n 1)"
HBBR_BIN="$(find "$TMP_DIR" -type f -name hbbr | head -n 1)"
UTILS_BIN="$(find "$TMP_DIR" -type f -name rustdesk-utils | head -n 1 || true)"

if [[ -z "$HBBS_BIN" || -z "$HBBR_BIN" ]]; then
  echo "Failed to locate hbbs/hbbr binaries inside $ZIP_PATH" >&2
  exit 1
fi

mkdir -p "${INSTALL_DIR}/bin" "${INSTALL_DIR}/data"
chmod 700 "${INSTALL_DIR}/data"

systemctl stop rustdesk-hbbs rustdesk-hbbr 2>/dev/null || true

install -m 0755 "$HBBS_BIN" "${INSTALL_DIR}/bin/hbbs"
install -m 0755 "$HBBR_BIN" "${INSTALL_DIR}/bin/hbbr"
if [[ -n "$UTILS_BIN" ]]; then
  install -m 0755 "$UTILS_BIN" "${INSTALL_DIR}/bin/rustdesk-utils"
fi

cat > "${INSTALL_DIR}/relay.env" <<EOF
RUSTDESK_SERVER_HOST=${SERVER_HOST}
RUSTDESK_RELAY_PORT=${RELAY_PORT}
ALWAYS_USE_RELAY=${ALWAYS_USE_RELAY}
UDP_PUNCH=Y
IPV6_PUNCH=Y
EOF
chmod 600 "${INSTALL_DIR}/relay.env"

cat > /etc/systemd/system/rustdesk-hbbr.service <<EOF
[Unit]
Description=RustDesk Relay Server (hbbr)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${INSTALL_DIR}/data
EnvironmentFile=${INSTALL_DIR}/relay.env
ExecStart=${INSTALL_DIR}/bin/hbbr -k _
Restart=always
RestartSec=3
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/rustdesk-hbbs.service <<EOF
[Unit]
Description=RustDesk ID/Rendezvous Server (hbbs)
After=network-online.target rustdesk-hbbr.service
Wants=network-online.target rustdesk-hbbr.service

[Service]
Type=simple
WorkingDirectory=${INSTALL_DIR}/data
EnvironmentFile=${INSTALL_DIR}/relay.env
ExecStart=${INSTALL_DIR}/bin/hbbs -r \${RUSTDESK_SERVER_HOST}:\${RUSTDESK_RELAY_PORT} -k _
Restart=always
RestartSec=3
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable rustdesk-hbbs rustdesk-hbbr

# Start hbbs first on initial run so only one daemon generates the Ed25519 keypair.
systemctl start rustdesk-hbbs
for _ in $(seq 1 20); do
  if [[ -s "${INSTALL_DIR}/data/id_ed25519.pub" ]]; then
    break
  fi
  sleep 0.5
done

systemctl start rustdesk-hbbr

echo "=== Services ==="
systemctl is-active rustdesk-hbbs rustdesk-hbbr
echo "=== Public Key (id_ed25519.pub) ==="
cat "${INSTALL_DIR}/data/id_ed25519.pub"
echo ""
