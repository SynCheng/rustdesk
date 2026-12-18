# Phase 0：仓库基线、自建中继与双端编译指南

> 本文档对应 [PROJECT_PLAN.md](../../PROJECT_PLAN.md) 的 **Phase 0（仓库初始化与基线编译跑通）**，所有工具链版本均直接对齐 `rustdesk/rustdesk` `1.5.5` 官方 CI（`.github/workflows/flutter-build.yml` 与 `.github/workflows/bridge.yml`）。

---

## 1. 上游基线记录（Upstream Baseline）

| 项目 | 记录值 |
| :--- | :--- |
| 上游仓库 (`upstream`) | `https://github.com/rustdesk/rustdesk.git` |
| 锁定基线 Tag | `1.5.5` |
| 主仓基线 Commit | `c8fcee54fa301850cbe22190e0c2dc38ba4f67bf` |
| 子模块 `libs/hbb_common` | `4aa4ed26519b15ede45ca3fa5b955c687b4cd3ae` |
| 纯净上游分支（只读参考） | `upstream-1.5.5` |
| 个人开发主分支 | `dev/personal` |

### 1.1 关联你的个人 GitHub Fork（供 Win / Mac 双机同步）
1. 在 GitHub 上 Fork [`rustdesk/rustdesk`](https://github.com/rustdesk/rustdesk) 到你的个人账号（例如 `https://github.com/<你的用户名>/rustdesk.git`）。
2. 在本仓库执行以下命令关联 `origin` 并推送个人分支：
   ```powershell
   git remote add origin https://github.com/<你的用户名>/rustdesk.git
   git push -u origin dev/personal
   ```
3. 在 MacBook Air 上拉取本仓库（包含子模块）：
   ```bash
   git clone --recurse-submodules -b dev/personal https://github.com/<你的用户名>/rustdesk.git
   cd rustdesk
   git remote add upstream https://github.com/rustdesk/rustdesk.git
   ```

> [!NOTE]
> 如果你本地是以浅克隆初始化的（`--depth 1`），推送到已 Fork 的 GitHub 仓库通常可直接成功；若 Git 提示历史不完整，只需执行一次 `git fetch --unshallow upstream` 补齐历史后再 `git push`。

### 1.2 后续同步上游新版本（示例）
```bash
git fetch upstream --tags
git checkout -b dev/personal-rebase-1.5.x dev/personal
git rebase refs/tags/<新版本号>
git submodule update --init --recursive
```

---

## 2. 自建中继服务器部署（hbbs + hbbr）

完整部署模板、防火墙脚本与连通性验证脚本已整理在 [`deploy/relay/`](../../deploy/relay/README.md)：
* [`deploy/relay/docker-compose.yml`](../../deploy/relay/docker-compose.yml)：Linux VPS 推荐配置（`network_mode: host` + `-k _` 强制密钥鉴权）
* [`deploy/relay/.env.example`](../../deploy/relay/.env.example)：环境变量模板
* [`deploy/relay/setup-firewall.sh`](../../deploy/relay/setup-firewall.sh)：UFW / firewalld 端口放行脚本
* [`deploy/relay/verify-relay.ps1`](../../deploy/relay/verify-relay.ps1)：Windows 端连通性探测脚本
* [`deploy/relay/verify-relay.sh`](../../deploy/relay/verify-relay.sh)：macOS / Linux 端连通性探测脚本

请先按 [`deploy/relay/README.md`](../../deploy/relay/README.md) 在你的 Linux 云服务器上完成部署并拿到 `./data/id_ed25519.pub` 公钥。

---

## 3. Windows x64 本地基线编译指南（寝室主被控端）

### 3.1 当前 Windows 机器环境诊断（已实测）

| 工具 / 组件 | 当前状态 | 1.5.5 CI 要求 / 建议 |
| :--- | :--- | :--- |
| Git | 已安装 (`2.54.0`) | 满足 |
| Visual Studio 2022 Community | 已安装 | 需确认已勾选「使用 C++ 的桌面开发」（MSVC + CMake + Win10/11 SDK） |
| Rust / Cargo | 已安装 (`1.100.1`) | 建议同时安装 `1.75`（CI 锁定版本），避免高版本编译器兼容差异 |
| LLVM / Clang | **未检测到** | **必需**：安装 LLVM `15.0.6` 并勾选加入 PATH（设置 `LIBCLANG_PATH`） |
| Flutter SDK | **未检测到** | **必需**：Windows x64 需锁定 **Flutter `3.24.5`** |
| vcpkg | **未检测到** | **必需**：安装到 `C:\vcpkg`，锁定 Commit `9e593bb18ea69cc5095e012465dcd675a822ed0d` |
| Python 3 | 仅检测到 LibreOffice 内置 `python.exe` | **建议安装独立 Python 3.12** 并加入 PATH，避免环境变量/依赖污染 |

> [!NOTE]
> **路径规范**：`vcpkg`、CMake、Flutter Windows Runner 在含空格路径下容易出现构建异常；当前工作区已规范为无空格路径 `E:\remote-control`。

### 3.2 工具链准备步骤（PowerShell）

1. **安装并切换本项目 Rust 工具链（`1.75`）**：
   ```powershell
   rustup toolchain install 1.75 --target x86_64-pc-windows-msvc --component rustfmt
   # 仅在当前仓库目录生效，不影响全局默认 Rust 版本
   rustup override set 1.75
   ```
2. **安装 LLVM `15.0.6`**（从 GitHub Releases 下载 `LLVM-15.0.6-win64.exe` 安装并加入系统 PATH）。
3. **安装 Flutter `3.24.5`**（例如解压到 `C:\src\flutter`，将 `C:\src\flutter\bin` 加入 PATH）：
   ```powershell
   flutter --version
   flutter doctor -v
   flutter precache --windows
   ```
   按 1.5.5 CI 对 Flutter `3.24.5` 应用下拉筛选补丁（在 Git Bash 中执行）：
   ```bash
   cp .github/patches/flutter_3.24.4_dropdown_menu_enableFilter.diff "$(dirname "$(dirname "$(which flutter)")")"
   (cd "$(dirname "$(dirname "$(which flutter)")")" && git apply flutter_3.24.4_dropdown_menu_enableFilter.diff)
   ```
4. **安装 `vcpkg` 并按 `vcpkg.json` Manifest 模式安装 C++ 依赖**：
   ```powershell
   git clone https://github.com/microsoft/vcpkg C:\vcpkg
   git -C C:\vcpkg checkout 9e593bb18ea69cc5095e012465dcd675a822ed0d
   C:\vcpkg\bootstrap-vcpkg.bat

   # 设置环境变量（建议同时写入系统环境变量）
   $env:VCPKG_ROOT = "C:\vcpkg"
   $env:VCPKG_DEFAULT_HOST_TRIPLET = "x64-windows-static"

   # 在仓库根目录执行（自动读取仓库根目录 vcpkg.json 与 ./res/vcpkg overlay）
   & "$env:VCPKG_ROOT\vcpkg.exe" install --triplet x64-windows-static --x-install-root="$env:VCPKG_ROOT\installed"
   ```
5. **拉取 Flutter 依赖并生成 Rust-Flutter Bridge 代码**：
   ```powershell
   Push-Location flutter
   flutter pub get --enforce-lockfile
   Pop-Location

   cargo install cargo-expand --version 1.0.95 --locked
   cargo install flutter_rust_bridge_codegen --version 1.80.1 --features "uuid" --locked

   flutter_rust_bridge_codegen `
     --rust-input ./src/flutter_ffi.rs `
     --dart-output ./flutter/lib/generated_bridge.dart `
     --c-output ./flutter/macos/Runner/bridge_generated.h
   ```
6. **执行 Windows x64 基线编译（开启硬件编解码与 VRAM 采集）**：
   ```powershell
   # 本机实测便携工具链位于 E:\dev-tools\（已安装 Flutter 3.24.5 + 定制引擎 + 补丁、LLVM 15.0.6、vcpkg 9e593bb18e）
   $env:PATH = "E:\dev-tools\flutter\bin;E:\dev-tools\llvm-15.0.6\bin;$env:PATH"
   $env:VCPKG_ROOT = "E:\dev-tools\vcpkg"
   $env:VCPKG_DEFAULT_HOST_TRIPLET = "x64-windows-static"
   $env:LIBCLANG_PATH = "E:\dev-tools\llvm-15.0.6\bin"
   python .\build.py --portable --flutter --skip-portable-pack --hwcodec --vram
   ```
   编译产物位于：`flutter\build\windows\x64\runner\Release\rustdesk.exe`（及其同目录 DLL 与 `data/`）。

---

## 4. macOS 本地基线编译指南（MacBook Air 主控端）

> 请先确认你的 MacBook Air 芯片架构：`uname -m`（`arm64` 为 Apple Silicon M 系列，`x86_64` 为 Intel）。

### 4.1 Apple Silicon（`arm64`，M1/M2/M3/M4）— 最重要注意点

`rustdesk 1.5.5` 在 macOS `arm64` 上有几项与旧教程完全不同的 CI 要求：
1. **Rust 版本必须 ≥ `1.81`**（`cidre` 依赖要求）：
   ```bash
   rustup toolchain install 1.81 --target aarch64-apple-darwin --component rustfmt
   rustup override set 1.81
   ```
2. **Homebrew 基础依赖 + 独立安装 NASM `2.16.03`**：
   ```bash
   xcode-select --install
   brew install llvm create-dmg pkg-config gnu-sed cmake ninja

   # 警告：不要运行 brew install nasm（会安装不兼容的 NASM 3.x，导致 aom/vpx 汇编失败）
   curl -LO https://www.nasm.us/pub/nasm/releasebuilds/2.16.03/macosx/nasm-2.16.03-macosx.zip
   unzip nasm-2.16.03-macosx.zip
   sudo cp nasm-2.16.03/nasm /usr/local/bin/nasm
   nasm --version
   ```
3. **Flutter 必须使用 `3.44.9`**（CI 明确说明 `3.24.5` 在 macOS arm64 上存在 `attributedSubstringForProposedRange` 崩溃）：
   ```bash
   # 安装 Flutter 3.44.9（可用 fvm 或官方归档解压）后：
   flutter config --no-enable-swift-package-manager

   # Flutter issue #133533 规避补丁
   FLUTTER_BIN_DIR="$(dirname "$(which flutter)")"
   sed -i '' 's/_setFramesEnabledState(false);/\/\/_setFramesEnabledState(false);/g' \
     "$FLUTTER_BIN_DIR/../packages/flutter/lib/src/scheduler/binding.dart"

   # 为 1.5.5 应用 Flutter 3.44 源码适配补丁（注意使用 GNU sed）
   export PATH="$(brew --prefix gnu-sed)/libexec/gnubin:$PATH"
   bash .github/patches/apply_flutter_3.44_source_patches.sh

   (cd flutter && flutter pub get --enforce-lockfile)
   ```
   *(注意：运行 `apply_flutter_3.44_source_patches.sh` 会临时修改工作区中的 Dart/pubspec 文件；在 Phase 0 跑通编译验证时请勿把这些临时补丁误提交到 `dev/personal`，或等 Phase 2 统一决定是否保留。)*
4. **vcpkg Manifest 安装**：
   ```bash
   git clone https://github.com/microsoft/vcpkg ~/vcpkg
   git -C ~/vcpkg checkout 9e593bb18ea69cc5095e012465dcd675a822ed0d
   ~/vcpkg/bootstrap-vcpkg.sh
   export VCPKG_ROOT="$HOME/vcpkg"

   # 在仓库根目录执行
   "$VCPKG_ROOT/vcpkg" install --x-install-root="$VCPKG_ROOT/installed"
   ```
5. **生成 Bridge 并执行基线编译**：
   ```bash
   cargo install cargo-expand --version 1.0.95 --locked
   cargo install flutter_rust_bridge_codegen --version 1.80.1 --features "uuid" --locked

   flutter_rust_bridge_codegen \
     --rust-input ./src/flutter_ffi.rs \
     --dart-output ./flutter/lib/generated_bridge.dart \
     --c-output ./flutter/macos/Runner/bridge_generated.h
   cp ./flutter/macos/Runner/bridge_generated.h ./flutter/ios/Runner/bridge_generated.h

   export MACOSX_DEPLOYMENT_TARGET=12.3
   ./build.py --flutter --hwcodec --unix-file-copy-paste --screencapturekit
   ```
   编译产物位于：`flutter/build/macos/Build/Products/Release/RustDesk.app`。

### 4.2 Intel Mac（`x86_64`）差异
* Flutter 使用 **`3.24.5`**（不运行 `apply_flutter_3.44_source_patches.sh`，改应用 `.github/patches/flutter_3.24.4_dropdown_menu_enableFilter.diff`）。
* 编译命令无需 `--screencapturekit`：
  ```bash
  ./build.py --flutter --hwcodec --unix-file-copy-paste
  ```

### 4.3 macOS 首次运行权限检查
在「系统设置 → 隐私与安全性」中为本地编译出的 `RustDesk.app` 授予：
* **辅助功能（Accessibility）**
* **输入监控（Input Monitoring）**
* **屏幕录制（Screen Recording）**（仅当 Mac 也偶尔作为被控端时必需）

---

## 5. Phase 0 验收清单

- [x] 本地仓库已基于 `rustdesk/rustdesk` Tag `1.5.5` 初始化并拉取 `libs/hbb_common` 子模块
- [x] `deploy/relay/` 自建中继部署与检测套件已就绪
- [x] 已在 GitHub 创建个人 Fork（`SynCheng/rustdesk`）并执行 `git remote add origin ... && git push -u origin dev/personal`
- [x] 已在 Linux 云服务器启动 `hbbs` + `hbbr`（`-k _`，原生 `systemd`），通过 `verify-relay.ps1` 端口测试（RTT ~6–8 ms）
- [x] 已在 Windows 寝室主机完成未改代码的基线编译运行（`rustdesk.exe` + `librustdesk.dll` + `dylib_virtual_display.dll`，开启 `hwcodec,vram`）
- [ ] 已在 MacBook Air 完成未改代码的基线编译运行
- [ ] **最终验收**：MacBook Air 经由自建中继成功连接寝室 Windows 并正常操作桌面，确认 P2P / Relay 状态与延迟表现
