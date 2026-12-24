#!/usr/bin/env bash
set -euo pipefail

# 可选一键部署轻量 STUN 服务（仅用于帮助 Mac 与 Windows 完成 P2P 直连打洞，绝不转发视频流量！）
# Usage:
#   sudo bash install-stun.sh
#
# 原理（大白话）：
#   STUN 只告诉 Mac 和 Windows 各自的外网地址，每次连接仅消耗约 100 字节；
#   开启 --stun-only 后绝不充当流量中继，配合新版客户端的 WebRTC P2P 可大幅降低 VPS 流量。

if [[ $EUID -ne 0 ]]; then
  echo "请使用 root 运行：sudo bash install-stun.sh" >&2
  exit 1
fi

if command -v apt-get >/dev/null 2>&1; then
  apt-get update -y
  DEBIAN_FRONTEND=noninteractive apt-get install -y coturn
elif command -v dnf >/dev/null 2>&1; then
  dnf install -y coturn
elif command -v yum >/dev/null 2>&1; then
  yum install -y epel-release || true
  yum install -y coturn
else
  echo "未识别的 Linux 包管理器，请手动安装 coturn。" >&2
  exit 1
fi

cat > /etc/turnserver.conf <<'EOF'
# 仅开启 STUN 打洞辅助，严禁作为中继转发任何画面流量
stun-only
listening-port=3478
no-tls
no-dtls
no-cli
simple-log
EOF

if [[ -f /etc/default/coturn ]]; then
  sed -i 's/^#\?TURNSERVER_ENABLED=.*/TURNSERVER_ENABLED=1/' /etc/default/coturn
fi

systemctl enable coturn
systemctl restart coturn
systemctl is-active coturn

echo ""
echo "=== STUN 打洞辅助服务已就绪（UDP 3478，0 画面中继流量） ==="
echo "请确认云厂商安全组已放行 UDP 3478，并在 RustDesk 客户端设置 -> 网络 -> ICE 服务器填入："
echo "  stun:<你的VPS域名或IP>:3478"
