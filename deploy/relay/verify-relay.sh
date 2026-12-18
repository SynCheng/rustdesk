#!/usr/bin/env bash
set -euo pipefail

# Verify connectivity from macOS (MacBook Air) or Linux to your self-hosted RustDesk server.
# Usage:
#   bash verify-relay.sh rustdesk.example.com

if [[ $# -lt 1 ]]; then
  echo "Usage: bash $0 <server-host-or-ip>" >&2
  exit 1
fi

HOST="$1"
echo "=== RustDesk Self-Hosted Relay Connectivity Check ==="
echo "Target Host: ${HOST}"
echo ""

FAIL=0
check_tcp() {
  local port="$1"
  local desc="$2"
  if command -v nc >/dev/null 2>&1; then
    if nc -z -G 3 -w 3 "$HOST" "$port" >/dev/null 2>&1 || nc -z -w 3 "$HOST" "$port" >/dev/null 2>&1; then
      echo "[PASS] TCP ${port} (${desc})"
    else
      echo "[FAIL] TCP ${port} (${desc})"
      FAIL=1
    fi
  else
    if timeout 3 bash -c "cat < /dev/null > /dev/tcp/${HOST}/${port}" 2>/dev/null; then
      echo "[PASS] TCP ${port} (${desc})"
    else
      echo "[FAIL] TCP ${port} (${desc})"
      FAIL=1
    fi
  fi
}

check_tcp 21115 "hbbs NAT type test"
check_tcp 21116 "hbbs TCP hole punching / ID"
check_tcp 21117 "hbbr Relay server"

echo ""
echo "[INFO] Measuring ICMP latency (if allowed by VPS):"
ping -c 4 "$HOST" || echo "[WARN] ICMP ping blocked or unavailable (does not affect RustDesk if TCP/UDP ports pass)."

echo ""
if [[ $FAIL -eq 0 ]]; then
  echo "Summary: Core TCP ports are reachable. Remember to verify UDP 21116 by checking RustDesk client status ('Ready')."
  exit 0
else
  echo "Summary: One or more required TCP ports failed. Check VPS firewall and Cloud Security Group."
  exit 2
fi
