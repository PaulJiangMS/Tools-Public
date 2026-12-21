---
name: copilot-direct-connect
description: "为 Codex 配置 GitHub Copilot Enterprise 直连。自动安装 GitHub CLI、引导登录、验证 WebSocket 连接，并按需设为默认。"
---

# GitHub Copilot Enterprise 直连

用户要求配置时，完成检查、登录、验证和写入。只要求检查时，不安装软件或启动登录。

## 检查环境

在本文件所在目录使用 PowerShell 7：

```powershell
pwsh -NoProfile -File ./scripts/setup.ps1
```

返回 `preflight` 后继续。若已存在同名配置，保留原设置，不重复登录。

## 配置并验证

```powershell
pwsh -NoProfile -File ./scripts/setup.ps1 -Apply
```

- 用户要求设为默认时追加 `-SetDefault`，指定模型时追加 `-Model` 和模型名。
- 脚本会通过 WinGet 安装缺少的 GitHub CLI。若提示登录，请用户在弹出的窗口和浏览器中确认有 Copilot Enterprise 权限的 GitHub.com 账号。等待同一进程继续，不索取设备码或令牌。
- 脚本通过 GitHub CLI 提供认证，在隔离目录中发送一次最小模型请求。只有 WebSocket 握手成功、未回退至 HTTP 且模型正常回复，才写入配置。
- 仅在返回 `configured` 且 `websocket_verified` 为真时报告成功。说明默认模型是否已切换，并提示用户重新打开 Codex、新建会话。

登录取消或验证失败时，说明失败阶段。若访问被拒，检查账号、客户端和模型权限；若握手失败，检查网络是否支持 WebSocket。不要输出凭据、完整配置或原始日志。
