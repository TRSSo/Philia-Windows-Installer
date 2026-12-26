# Philia-Windows-Installer

[Philia](https://github.com/TRSSo/Philia) Windows 一键安装程序（PowerShell + WinForms + MSYS2）。

## 主要特性

- **多镜像自动回退**：克隆 `Philia` 与 `Philia-WebUI` 时按所选镜像优先级在 GitHub / Gitee 间自动回退；若所有镜像均无法克隆 `Philia-WebUI`，会记录错误日志至 `app/Log/install.log` 并提示用户在 TUI 插件管理中重试，而不再静默删除目录。
- **可选 WebUI 默认配置引导**：安装完成后可一键生成 `app/Project/App/WebUI/config.yml`，自动填充随机访问令牌（`access_token`）及安全默认值（`host: 127.0.0.1`、`port: 2530`、`trust_proxy: false`、`auto_restart: true`），不会覆盖已有配置。
- **可选 `philia-rs` 下载助手**：支持可选从 GitHub / GitCode Releases 下载最新的 `philia-rs-windows-x64.exe` 至安装目录。
- **保留数据重装**：覆盖安装时可选择保留 `app/` 目录下的项目数据与配置。
- **快捷方式集成**：自动创建桌面与开始菜单的 TUI、WebUI（如存在 `webui.cmd`）、命令行及卸载快捷方式。

## 使用说明

1. 从 [Releases](https://github.com/TRSSo/Philia-Windows-Installer/releases) 下载并解压安装包（或参考 [Philia 官方文档](https://p.trss.me)）。
2. 运行安装程序，选择安装目录与代码镜像源。
3. 按提示选择是否自动生成 `Project/App/WebUI/config.yml` 及是否下载 `philia-rs.exe`。
4. 安装完成后可通过桌面快捷方式启动 `Philia TUI` 或 `Philia WebUI`。

## 相关链接

- 文档：https://p.trss.me
- 核心运行时（TS）：https://github.com/TRSSo/Philia
- 原生运行时（Rust）：https://github.com/TRSSo/philia-rs
- WebUI 管理面板：https://github.com/TRSSo/Philia-WebUI

## 双安装形态一致性（SFX 与 WinAppImg）

- **SFX 自解压安装包（`.sfx.exe`）** 与 **WinAppImg 便携镜像（`.win-appimg.exe`）** 均内置多镜像源自动回退（所选源 → GitHub → Gitee）、`Philia-WebUI` 预装失败日志保留（`Log/install.log`）以及首次托管 WebUI 配置（`Project/App/WebUI/config.yml`，含随机 `access_token` 与端口 `2530`）自动初始化。
