---
name: codex-ghc-api-connection
description: "为 Codex 配置 GitHub Copilot 连接。先让用户选择 Direct Connection（企业直连）或 API Proxy（本地代理），自动部署代理、引导登录、配置自启并验证连接。"
---

# codex-ghc-api-connection

## 先选择连接方式

开始配置或检查时，如果用户还没有指定方式，第一步就展示以下两个选项并等待选择：

**你想用哪种方式连接 GitHub Copilot？**

1. **Direct Connection**：直连 GitHub Copilot Enterprise，使用 GitHub CLI 登录，走 WebSocket。
2. **API Proxy**：使用本地 HTTP 代理，默认 `http://127.0.0.1:4141`。自动复用已有代理，或安装内置 Node.js 服务并设为登录时启动。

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

自动处理以下步骤，用户无需手动安装代理。指定其他端口时两条命令都追加 `-ProxyPort` 和端口号。

1. 若端口上已有兼容服务，检查其模型目录并复用，不接管该服务的登录或启动项。遇到不兼容服务时停止，不结束占用端口的进程。
2. 若没有服务，检查 Node.js 22 或更高版本，缺少时用 WinGet 安装 LTS。把内置代理安装到当前用户的应用数据目录。它只监听 `127.0.0.1`，只向 GitHub Copilot Enterprise 转发模型请求。
3. 内置代理使用 GitHub CLI 登录；缺少时自动安装。出现授权窗口时，请用户在 GitHub 确认账号和权限。不要在聊天里收集令牌或设备码。
4. 后台启动代理并等待就绪，在当前用户的 Windows 启动文件夹创建快捷方式。若不需要新增自启，执行时追加 `-NoAutoStart`。要关闭已有自启，打开 `shell:startup`，移除对应端口的 `Codex Copilot API Proxy` 快捷方式。
5. 用临时配置验证 Responses 请求。成功后保存 Codex 设置。失败时撤销本次新建的启动项和进程，保留既有服务和配置。

## 验证与保存

- 预检返回 `preflight` 后继续。若返回 `selection_required`，回到选择步骤。若返回 `already_configured`，告知用户已有该连接；只有用户要求切换默认连接时才继续。
- 用户要求切换或设为默认时，在第二条命令追加 `-SetDefault`；指定模型时追加 `-Model` 和模型名。两种配置可以共存，不覆盖同名但内容不同的设置。
- 脚本使用隔离目录进行一次最小模型测试。仅当 `configured` 且 `connection_verified` 为真时报告成功。直连还要求 `websocket_verified` 为真；代理使用 HTTP，不要求 WebSocket。
- 告知用户所选方式和默认值是否已切换。切换后重新打开 Codex 并新建会话。验证失败时说明失败阶段，保留原配置，不显示凭据、完整配置或原始日志。
