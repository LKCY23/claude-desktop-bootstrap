# Claude Mac mini 第三方生态总览与架构

本文档记录 `Claude Bootstrap v3` 所在的整套 Mac mini 第三方 Claude 工作环境分层架构，便于日常运维与后续迭代对照。

## 四层解耦架构

1. **手机远程入口（`Claude 3P` iOS PWA）**
   * 通过公网 HTTPS 中继（如 `https://reach.example.com:8443`）访问，使用专属 `Claude 3P` 主屏幕图标，支持一次性扫码配对、90 天滑动自动续期，且 Mac mini / Reach 重启免重扫。
2. **公网中继层（自建云主机 HTTPS 中继）**
   * `Nginx :8443 ssl`（Let's Encrypt 自动续期证书，可与 `:443` 现有服务隔离）+ `claude-reach-relay.service`（`127.0.0.1:8787`），纯流量转发，零对话历史与零密钥落盘。
3. **Mac mini 后台与桌面控制层**
   * **`Claude Bootstrap v3`**（`~/Applications/Claude Bootstrap.app`）：原生 SwiftUI 总控台（Dock + 菜单栏双驻留），只读聚合状态并协调操作，退出不影响任何后台服务；内置**上下文保护**（`daily/context_guard.py` + `~/.local/share/claude-bootstrap/context-models.json`，按 CC Switch 供应商自动写入保守 `autoCompactWindow`）、**PDF Read Hook**（`daily/pdf_read_hook.py` + 原生 `BootstrapPDF`）与本地用量统计。
   * **`Claude Reach`**（`io.claudespace.reach` + `io.claudespace.reach-connector` LaunchAgent）：以**统一本机模式（`nativeMode`）**直接共享 `~/.claude` 配置与 `~/.claude/projects/` 会话库，由官方 Claude Agent SDK `0.3.332` + Claude Code `2.1.332` 驱动，支持 VAPID Web Push 后台锁屏通知与并发写入保护；详细设计见 `claude-reach/docs/unified-native-sessions.md`。
4. **基础配置与路由层**
   * **`claude-config v0.12.x` + `claude-config-data`**：声明式配置真相源，无侵入管理 `Claude Desktop 7.x` 偏好与插件，不破坏 `/Applications/Claude.app` 签名。
   * **`CC Switch`**：本机回环模型路由代理，Reach、Desktop、终端 CLI 统一走本地代理，模型切换全链路生效。
