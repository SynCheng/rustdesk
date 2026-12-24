#!/usr/bin/env bash
set -euo pipefail

# Open required RustDesk OSS ports on Linux VPS (supports ufw and firewalld).
# Usage:
#   sudo bash setup-firewall.sh             # Core desktop/mobile ports + STUN (recommended)
#   sudo bash setup-firewall.sh --with-web  # Also open 21118/tcp and 21119/tcp (Web client)

WITH_WEB=false
if [[ "${1:-}" == "--with-web" ]]; then
  WITH_WEB=true
fi

if [[ $EUID -ne 0 ]]; then
  echo "Please run as root (e.g., sudo bash setup-firewall.sh)." >&2
  exit 1
fi

TCP_PORTS=(21115 21116 21117)
UDP_PORTS=(21116 3478)

if [[ "$WITH_WEB" == "true" ]]; then
  TCP_PORTS+=(21118 21119)
fi

if command -v ufw >/dev/null 2>&1; then
  echo "[ufw] Opening RustDesk ports..."
  for p in "${TCP_PORTS[@]}"; do
    ufw allow "${p}/tcp" comment "RustDesk"
  done
  for p in "${UDP_PORTS[@]}"; do
    ufw allow "${p}/udp" comment "RustDesk"
  done
  ufw status verbose
elif command -v firewall-cmd >/dev/null 2>&1; then
  echo "[firewalld] Opening RustDesk ports..."
  for p in "${TCP_PORTS[@]}"; do
    firewall-cmd --permanent --add-port="${p}/tcp"
  done
  for p in "${UDP_PORTS[@]}"; do
    firewall-cmd --permanent --add-port="${p}/udp"
  done
  firewall-cmd --reload
  firewall-cmd --list-ports
else
  echo "Neither ufw nor firewalld was found."
  echo "Please open these ports manually in your OS firewall:"
  echo "  TCP: ${TCP_PORTS[*]}"
  echo "  UDP: ${UDP_PORTS[*]}"
fi

echo ""
echo "REMINDER: Also open the exact same ports in your Cloud Provider Security Group / Firewall console:"
echo "  TCP: ${TCP_PORTS[*]}"
echo "  UDP: ${UDP_PORTS[*]}"
