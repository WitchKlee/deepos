# DeepOS

> 基于 [`ccch1mneyyy/dsh-Go`](https://github.com/ccch1mneyyy/dsh-Go)（`v1.6.1`，AGPL-3.0）二次修改的 **Android 精简 Agent 核心版**（独立包名 `app.deepos`，可与原版并存安装）。

## 相比原版的核心优化（Plan B 精简路线）

1. **移除全部远程遥测与单点域名依赖**
   - 彻底移除 App 端匿名用量统计与设备上行（`app/lib/usage/`、`UsagePlugin.kt` 及相关弹窗/设置项）；
   - 在运行时启动层（`DshProcess.kt`）对 PRoot / Tawcroot / Direct 全路径强制注入 `DSH_TELEMETRY_DISABLED=1`、`OTEL_SDK_DISABLED=true`、`DO_NOT_TRACK=1`、`DISABLE_TELEMETRY=1`，彻底关闭 DSH 引擎侧 OpenTelemetry 遥测；
   - 清除 `app/lib/` 中全部活跃 `dshtui.com` 硬编码，自更新指向本仓库 GitHub Releases，插件市场改为 GitHub Raw + jsDelivr 多源回退；
   - 保持 ML Kit 仅在远程扫码配对时按需反射初始化（禁止启动期自动初始化），并移除 ML Kit 中文 OCR 依赖。

2. **聚焦核心 Agent，大幅裁剪非核心模块与代码体量**
   - **已裁剪**：酒馆（`packages/dsh_tavern` 等 ~28.4 万行）、手机无障碍控屏与后台操控（`phone/`、Shizuku、libadb、ML Kit OCR 等 ~4.9 万行）、伙伴小屋 Live2D 与记忆库（`companion/` 与 `dsh_client` 伙伴存储 ~6.7 万行）、悬浮桌宠（`pets/`）、社区/论坛/工坊/托管分享（`forum/`、`workshop/`、`share_hosted/`）、iOS / 鸿蒙宿主目录及 311 MB 黄金测试截图；
   - **完整保留**：本机 Ubuntu 24.04 + Node 24 + **Python 3.12** + DSH 引擎（含 `Tawcroot` 加速与 `boot-cache`）、120Hz 流式聊天渲染、终端、插件与工作区、**端上语音（Sherpa-ONNX / TTS / 语音通话）**、**WebRTC 远程隧道（`dsh_remote`）**、**SSH 远程连接（`dartssh2`）**。

3. **权限最小化与 P0 运行时修复**
   - 移除了无障碍服务（`BIND_ACCESSIBILITY_SERVICE`）、悬浮窗（`SYSTEM_ALERT_WINDOW`）、写安全设置（`WRITE_SECURE_SETTINGS`）、使用情况统计（`PACKAGE_USAGE_STATS`）、录屏（`FOREGROUND_SERVICE_MEDIA_PROJECTION`）、Shizuku、日历、闹钟等高危权限与后台组件；
   - 修复 `L2sMigration.kt` 遇到悬空符号链接时拒绝清理 `root/.l2s` 导致永久锁死慢速 PRoot 的问题（上游 #2334）。

## 自动构建与下载（GitHub Actions）

本仓库通过 [`.github/workflows/build-apk.yml`](.github/workflows/build-apk.yml) 自动构建包含完整运行时（Ubuntu + Node 24 + Python 3.12 + DSH + `libtawcroot.so`）的 ARM64 Release APK：

- 每次推送 `main` 或手动触发 `Build DeepOS APK` 工作流后，可在 Actions 运行详情页的 **Artifacts** 中下载 `DeepOS-arm64-APK`；
- 推送 `v*` 标签（如 `v1.6.1-deepos.1`）时，会自动发布 GitHub Release 并附带 APK 与 `SHA256SUMS.txt`。

## 开源协议与致谢

本项目继承上游 [`ccch1mneyyy/dsh-Go`](https://github.com/ccch1mneyyy/dsh-Go) 的 **GNU AGPL-3.0** 协议（见 [`LICENSE`](LICENSE)、[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)、[`ASSETS.md`](ASSETS.md)）。本项目并非 DeepSeek 官方产品。
