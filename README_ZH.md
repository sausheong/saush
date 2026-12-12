# Saush 2.0.0

Saush 是一款适用于 iPhone 和 iPad 的免费开源 SSH 和 SFTP 终端。你可以连接远程服务器，也可以在设备上运行 64 位 Debian 13（ARM64），直接使用 Bash、Git、OpenSSH 和编程助手 Hand。

## 快速上手

- **SSH** — 点按 **… → Sessions → +** 保存服务器，或在终端执行 `ssh user@host`。
- **SFTP** — 在 **Sessions** 中点按服务器旁的 **…**，选择 **Browse Files**。
- **传输文件** — 点按工具栏上的 **…**，选择 **Import from Files…** 或 **Export a File…**。导入的文件保存在 `/root/Imports`。
- **网页预览** — 在 Debian 中启动服务器，点按地球图标，在顶部地址栏输入 `127.0.0.1:8080` 等地址。测试期间请让 Saush 保持在前台运行。

## 本地 Debian 环境

Saush 2.0.0 仅提供 Debian 13（ARM64）作为本地 Linux 环境。在本地标签页中运行以下命令，查看系统架构并安装 Python 3。

```sh
dpkg --print-architecture
apt update
apt install python3
```

## 使用 Hand

打开 **… → Settings → Hand Settings**，填写所选服务的 API 地址和模型 ID，按需填写 API 密钥。在项目目录中运行 `hand` 即可开始。

默认情况下，Hand 可以直接执行命令和修改文件。如需逐次确认，请使用 `hand --dangerously-skip-permissions=false` 启动。对话、文件内容和命令输出可能会发送给你选择的服务商。

[使用指南与构建步骤（英文）](README.md) · [隐私政策（英文）](PRIVACY.md)
