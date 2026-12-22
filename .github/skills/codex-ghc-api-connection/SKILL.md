---
name: codex-ghc-api-connection
description: "为 Codex 配置 GitHub Copilot 连接。先让用户选择 Direct Connection（企业直连）或 API Proxy（本地代理），验证所选连接后按需设为默认。"
---

# codex-ghc-api-connection

## 先选择连接方式

开始配置或检查时，如果用户还没有指定方式，第一步就展示以下两个选项并等待选择：

**你想用哪种方式连接 GitHub Copilot？**

1. **Direct Connection**：直连 GitHub Copilot Enterprise，使用 GitHub CLI 登录，走 WebSocket。
2. **API Proxy**：连接已运行的本地代理，默认地址为 `http://127.0.0.1:4141`，走 HTTP。

有单选控件时优先使用。用户已指定方式时直接沿用，不重复询问。未选定或取消时不执行预检、安装、登录、试连或写入。只询问原理时直接回答。

## 执行所选方式

在本文件所在目录使用 PowerShell 7。以下命令由 Agent 执行。每次只运行用户选定的一组；只要求检查时，仅运行第一条。

### Direct Connection

```powershell
pwsh -NoProfile -File ./scripts/setup.ps1 -Mode Direct
pwsh -NoProfile -File ./scripts/setup.ps1 -Mode Direct -Apply
```

脚本通过 WinGet 安装缺少的 GitHub CLI。如需登录，请用户在弹出的窗口和浏览器中确认有 Copilot Enterprise 权限的 GitHub.com 账号。等待同一进程继续，不索取设备码或凭据。

### API Proxy

```powershell
pwsh -NoProfile -File ./scripts/setup.ps1 -Mode Proxy
pwsh -NoProfile -File ./scripts/setup.ps1 -Mode Proxy -Apply
```

代理负责上游认证，不安装或调用 GitHub CLI。若用户指定其他本地端口，两条命令都追加 `-ProxyPort` 和端口号。脚本检查代理的 `/models`，再通过 Responses 接口验证模型回复。代理未启动或未授权时，提示用户检查代理服务、端口或登录状态，不自动切换连接方式。

## 验证与保存

- 预检返回 `preflight` 后继续。若返回 `selection_required`，回到选择步骤。若返回 `already_configured`，告知用户已有该连接；只有用户要求切换默认连接时才继续。
- 用户要求切换或设为默认时，在第二条命令追加 `-SetDefault`；指定模型时追加 `-Model` 和模型名。两种配置可以共存，不覆盖同名但内容不同的设置。
- 脚本使用隔离目录进行一次最小模型测试。仅当 `configured` 且 `connection_verified` 为真时报告成功。直连还要求 `websocket_verified` 为真；代理使用 HTTP，不要求 WebSocket。
- 告知用户所选方式和默认值是否已切换。切换后重新打开 Codex 并新建会话。验证失败时说明失败阶段，保留原配置，不显示凭据、完整配置或原始日志。
