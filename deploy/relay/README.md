# RustDesk 自建中继服务端部署方案（Phase 0）

本目录提供个人专用的 `rustdesk-server`（`hbbs` 信令/打洞服务 + `hbbr` 中继服务）Docker Compose 部署模板与连通性验证脚本，目标是为 **MacBook Air ↔ 寝室 Windows 主机** 提供低延迟、私密、抗校园网 NAT 隔离的连接基座。

---

## 1. 架构与安全设计说明

* **`network_mode: host`**：推荐在 Linux 云服务器上使用 Host 网络模式，使 `hbbs` 能直接看到客户端真实公网 IP 与端口，最大化 P2P 直连打洞成功率；打洞失败时（如校园网对称 NAT / 跨网隔离）自动无缝回落到 `hbbr` 中继。
* **强制密钥鉴权（`-k _`）**：`hbbs` 与 `hbbr` 均开启 `-k _`，并共享 `./data:/root` 数据卷。未配置你个人公钥（`id_ed25519.pub`）的客户端将被直接拒绝，防止他人白嫖服务器带宽。
* **最小端口暴露**：默认只开放桌面/移动端必需的 4 条端口规则，不开放 Web 客户端端口（21118/21119）与 Pro 控制台端口（21114）。

| 端口 | 协议 | 服务 | 用途 | 是否必需 |
| :--- | :--- | :--- | :--- | :--- |
| `21115` | TCP | `hbbs` | NAT 类型检测 | 必需 |
| `21116` | TCP | `hbbs` | TCP 打洞与连接信令 | 必需 |
| `21116` | **UDP** | `hbbs` | 设备 ID 注册、心跳保活与 UDP 打洞（最容易漏开） | **必需** |
| `21117` | TCP | `hbbr` | 中继转发服务（仅在打洞失败时兜底） | 必需 |
| `3478` | UDP | `coturn (STUN-only)` | 可选：只帮两端互相发现外网地址以建立 P2P 直连，**绝不转发视频流量** | 推荐（省流） |
| `21118` / `21119` | TCP | `hbbs`/`hbbr` | Web 客户端 WebSocket（个人场景无需开启） | 可选 |

---

## 0. 大白话省流说明：如何尽量不消耗云服务器流量？

* **直连（P2P）**：Mac 和 Windows 直接互传画面，**云服务器只帮忙牵一次线（几 KB），之后 0 流量**。
* **中继（Relay）**：只有两台电脑互相找不到对方时，画面才借道云服务器转发。
* 本仓库已自动做好 3 件事来省流：
  1. **客户端自动开启全部直连方式**（局域网 / IPv6 / UDP 打洞 / WebRTC），不再像官方默认那样对自建服禁用打洞；
  2. **自动中继省流保护**：万一落入中继，静态桌面重复帧上限自动从 30–200 帧压到 4 帧，默认码率档位自动限制在均衡档，避免空转烧流量；
  3. **服务端一键开启打洞**（`UDP_PUNCH=Y`、`IPV6_PUNCH=Y`），且可选运行 `sudo bash install-stun.sh` 在 VPS 上开启零视频流量的 STUN 辅助（只需云安全组多开 `UDP 3478`），进一步提高外网直连成功率。

---

## 2. Linux 云服务器部署步骤

本目录同时提供两种部署方式：
* **方式 A（推荐，轻量级低内存 VPS / 无需 Docker）**：使用官方静态二进制 + [`install-systemd.sh`](./install-systemd.sh) 托管为 `rustdesk-hbbs` / `rustdesk-hbbr` 系统服务（内存占用极低，不引入 Docker iptables 规则）。
* **方式 B（Docker Compose）**：使用 [`docker-compose.yml`](./docker-compose.yml) 容器化部署。

### 方式 A：原生二进制 + systemd 快速部署
1. 从 `rustdesk/rustdesk-server` Releases 下载 `rustdesk-server-linux-amd64.zip` 上传至服务器 `/tmp/`。
2. 在服务器执行安装与防火墙放行：
   ```bash
   sudo bash install-systemd.sh <你的域名或IP> /tmp/rustdesk-server-linux-amd64.zip
   sudo bash setup-firewall.sh
   ```
3. 脚本会自动以 `-k _` 启动服务、设置开机自启，并输出公钥 `/opt/rustdesk-relay/data/id_ed25519.pub`。常用管理命令：
   ```bash
   systemctl status rustdesk-hbbs rustdesk-hbbr
   journalctl -u rustdesk-hbbs -u rustdesk-hbbr -n 50 --no-pager
   ```

### 方式 B：Docker Compose 部署

#### 前置条件
* 一台具备公网 IPv4 的 Linux 服务器（推荐靠近寝室所在地区/运营商，带宽建议 ≥ 5–10 Mbps 以保证走中继时的 60Hz 办公清晰度）。
* 已安装 Docker 与 Docker Compose 插件（`docker compose version` 可正常输出）。

### 步骤 1：上传部署目录到云服务器
在本地将 `deploy/relay` 目录同步到服务器（例如 `/opt/rustdesk-relay`）：

```bash
scp -r deploy/relay user@<YOUR_VPS_IP>:/opt/rustdesk-relay
```

### 步骤 2：配置 `.env`
登录云服务器执行：

```bash
cd /opt/rustdesk-relay
cp .env.example .env
nano .env
```

将 `RUSTDESK_SERVER_HOST` 修改为你的 **服务器公网 IP 或已解析到该 IP 的域名**（不要带 `http://`，不要带端口号）：

```dotenv
RUSTDESK_SERVER_HOST=rustdesk.example.com
RUSTDESK_RELAY_PORT=21117
ALWAYS_USE_RELAY=N
TZ=Asia/Shanghai
```

### 步骤 3：放行防火墙与云安全组
1. 在云服务器系统内执行防火墙脚本：
   ```bash
   sudo bash setup-firewall.sh
   ```
2. **关键步骤**：登录云厂商控制台（阿里云/腾讯云/AWS 等），在**安全组 / 防火墙**入方向放行：
   * TCP：`21115`, `21116`, `21117`
   * UDP：`21116`

### 步骤 4：启动服务并获取公钥
```bash
docker compose up -d
docker compose ps
docker compose logs --tail=50
```

首次启动会自动在 `./data/` 生成 Ed25519 密钥对。查看并复制**公钥**：

```bash
cat ./data/id_ed25519.pub
```

> [!IMPORTANT]
> * **只向客户端填写 `id_ed25519.pub`（公钥）**，切勿泄露或提交 `id_ed25519`（私钥）。
> * 建议将 `./data/id_ed25519` 和 `./data/id_ed25519.pub` 离线加密备份；只要保留密钥对，日后迁移服务器时已编译/已配置的客户端只需更新域名 DNS 即可无缝继续使用。

---

## 3. 连通性验证（Windows 寝室主机 & MacBook Air）

### 3.1 端口探测脚本
* **在寝室 Windows（PowerShell）**：
  ```powershell
  .\deploy\relay\verify-relay.ps1 -ServerHost <你的域名或IP>
  ```
* **在 MacBook Air（macOS 终端）**：
  ```bash
  bash deploy/relay/verify-relay.sh <你的域名或IP>
  ```

确认 `21115/tcp`、`21116/tcp`、`21117/tcp` 均为 `[PASS]`，且观察 RTT 延迟。

### 3.2 客户端基线连通测试（Phase 0 验收）
在 Windows 和 Mac 上运行官方/本地编译的 RustDesk 客户端，进入 **设置 → 网络 → ID/中继服务器**：
* **ID 服务器**：`<你的域名或IP>`（默认使用 21116）
* **中继服务器**：`<你的域名或IP>`（留空也会由 `hbbs -r` 下发，显式填写更稳妥）
* **Key**：粘贴 `cat ./data/id_ed25519.pub` 输出的整行字符串

**验收表现**：
1. 两端主界面底部均显示 **「就绪 / Ready」**（绿色状态点）。
2. 在云服务器执行 `docker logs --tail=30 rustdesk-hbbs` 可看到设备注册记录。
3. 从 MacBook Air 输入寝室 Windows 的 ID 与密码成功连入桌面：
   * 顶部状态栏绿色盾牌 + 直连图标 = P2P 打洞成功（最优，几乎不占 VPS 带宽）。
   * 顶部状态栏中继图标 = 经由自建 `hbbr` 加密中继成功（校园网隔离场景下正常工作）。

---

## 4. 常见问题排查

* **客户端一直显示「正在连接 RustDesk 网络」而非「就绪」**：
  * 90% 是漏开了 **UDP 21116**（云安全组或系统防火墙），或 `Key` 拷贝时多带了换行/空格。
* **提示 `Key mismatch` / `Connection reset`**：
  * 检查两端客户端填写的 Key 是否与 `./data/id_ed25519.pub` 完全一致；检查 `hbbs` 与 `hbbr` 是否挂载到同一个 `./data:/root` 目录。
* **如果宿主机环境无法使用 `network_mode: host`**（如端口冲突或特殊容器平台）：
  * 可将 `docker-compose.yml` 中的 `network_mode: host` 改为显式 `ports:` 映射（`hbbs` 映射 `21115:21115`、`21116:21116`、`21116:21116/udp`；`hbbr` 映射 `21117:21117`），但注意 Bridge 模式下 P2P 打洞成功率可能下降并更频繁回落到中继。
