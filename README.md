# Philia-Windows-Installer

[Philia](https://github.com/TRSSo/Philia) Windows 一键安装程序（PowerShell + WinForms + MSYS2）。

## 主要特性

- **按所选源直连安装**：安装 `Philia` 与可选组件 `Philia-WebUI` 时严格使用用户在界面中选择的单一仓库源（GitHub / Gitee / GitLab / GitCode），不进行静默跨源回退；若克隆失败可直接返回重试或重新选择其他仓库源。
- **可选 WebUI 失败日志保护**：若可选组件 `Philia-WebUI` 从所选源克隆失败，会保留已安装的核心 `Philia` 目录，并将时间戳与仓库源信息追加写入 `Log/install.log`，便于后续排查或手动重试。
- **可选 WebUI 默认配置引导**：安装完成后可自动生成规范路径 `Project/WebUI/config.yml`，填充密码学随机 `access_token` 与唯一 ULID `id` 及安全默认值（`host: 127.0.0.1`、`port: 2530`、`trust_proxy: false`、`auto_restart: true`），不会覆盖已有配置。
- **可选 `philia-rs` 下载助手**：勾选后将从当前所选仓库源下载最新的 `philia-rs-windows-x64.exe` 至安装目录（GitLab 使用 `permalink/latest` 下载地址）。
- **原地更新与保留数据重装**：提供 `update.cmd`（及开始菜单 `Philia 更新.lnk` 快捷方式），在保留 `Project/` 与 `Log/` 数据的前提下基于各自已配置的 `origin` 更新 `Philia` 与 `plugin/*` 仓库，并在 `pnpm-lock.yaml` 变化时自动运行 `pnpm i`；覆盖安装时也可选择保留 `app/` 目录。
- **快捷方式集成**：自动创建桌面与开始菜单的 TUI、WebUI（自动携带 `--open`）、命令行及开始菜单的更新与卸载快捷方式。

## 使用说明

1. 从 [Releases](https://github.com/TRSSo/Philia-Windows-Installer/releases) 下载并解压安装包（或参考 [Philia 官方文档](https://p.trss.me)）。
2. 运行安装程序，选择安装目录与代码仓库源。
3. 按提示选择是否自动生成 `Project/WebUI/config.yml` 及是否下载 `philia-rs.exe`。
4. 安装完成后可通过桌面快捷方式启动 `Philia WebUI`、`Philia TUI` 或命令行（WinAppImg 便携版启动时提供 `WebUI`、`TUI`、`命令行` 三个按钮并默认进入 `WebUI`），或通过开始菜单 `Philia 更新` 执行原地更新。

## 相关链接

- 文档：https://p.trss.me
- 核心运行时（TS）：https://github.com/TRSSo/Philia
- 原生运行时（Rust）：https://github.com/TRSSo/philia-rs
- WebUI 管理面板：https://github.com/TRSSo/Philia-WebUI

## 双安装形态一致性（SFX 与 WinAppImg）

- **SFX 自解压安装包（`.sfx.exe`）** 与 **WinAppImg 便携镜像（`.win-appimg.exe`）** 均由各自原生代码（PowerShell / Rust）直接编排安装，不生成临时 `.sh` 脚本；严格使用用户所选单一仓库源、记录可选 `Philia-WebUI` 失败日志至 `Log/install.log`，并自动初始化规范路径 `Project/WebUI/config.yml`（随机 ULID `id`、16 字节随机 `access_token`、端口 `2530`）。
