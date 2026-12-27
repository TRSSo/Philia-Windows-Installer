#![windows_subsystem = "windows"]

use std::{
  env,
  fs::{self, OpenOptions},
  io::{Error, ErrorKind, Result, Write},
  os::windows::process::CommandExt,
  path::{Path, PathBuf},
  process::Command,
  ptr,
  time::{SystemTime, UNIX_EPOCH},
};

use runner::{
  dialog_countdown::optionbox_countdown,
  {dialog, ok, okcancel, option, retry},
};
use windows_sys::Win32::{
  Security::Cryptography::{BCRYPT_USE_SYSTEM_PREFERRED_RNG, BCryptGenRandom},
  System::Threading::{CREATE_NEW_CONSOLE, CREATE_NO_WINDOW},
};

const APP: &str = "Philia";
const WEBUI_APP: &str = "Philia-WebUI";
const OWNER: &str = "TRSSo";
const BRANCH: &str = "lib";
const SOURCES: &[&str] = &["GitHub", "Gitee", "GitLab", "GitCode"];
const REPOS: &[&str] = &[
  "https://github.com",
  "https://gitee.com",
  "https://gitlab.com",
  "https://gitcode.com",
];
const CROCKFORD_BASE32: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";

/// 启动对话框的三个选项按钮（默认进入 WebUI）
pub const LAUNCH_OPTIONS: &[&str] = &["WebUI", "TUI", "命令行"];

/// 默认选中及倒计时超时自动触发的按钮下标（0 = WebUI）
pub const DEFAULT_LAUNCH_INDEX: usize = 0;

/// 启动运行模式
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum LaunchMode {
  /// 启动 WebUI 管理面板并自动打开浏览器
  WebUi,
  /// 启动终端 TUI 界面
  Tui,
  /// 进入交互式命令行（fish）
  Cli,
}

impl LaunchMode {
  /// 将选项框返回的按钮下标映射为启动模式
  pub fn from_index(index: usize) -> Option<Self> {
    match index {
      0 => Some(Self::WebUi),
      1 => Some(Self::Tui),
      2 => Some(Self::Cli),
      _ => None,
    }
  }

  /// 对应的 MSYS2 启动命令（不使用双引号，避免 `msys2_shell.cmd` 参数展开截断）
  pub fn shell_script(self) -> &'static str {
    match self {
      Self::WebUi => {
        "fastfetch; node . webui --open; CODE=$?; [ $CODE -eq 0 -o $CODE -eq 130 ] && exit 0; echo -n '启动失败！按回车键退出...'; read; exit $CODE"
      }
      Self::Tui => {
        "fastfetch; node . tui; CODE=$?; [ $CODE -eq 0 -o $CODE -eq 130 ] && exit 0; echo -n '启动失败！按回车键退出...'; read; exit $CODE"
      }
      Self::Cli => "fish",
    }
  }
}

fn main() {
  // 1. 当前可执行文件所在文件夹；后续 git/node 都以此为工作目录
  let exe_dir = match env::current_exe()
    .ok()
    .and_then(|p| p.parent().map(Path::to_path_buf))
  {
    Some(p) => p,
    None => {
      ok!(
        dialog::Icon::Error,
        "启动失败",
        "无法定位可执行文件所在目录"
      );
      return;
    }
  };

  let app_dir = Path::new(APP);
  // 2. app 文件夹不存在 → 询问是否安装
  if !app_dir.exists() {
    if !okcancel!(
      "安装",
      &format!("是否安装 {APP} 到以下文件夹？"),
      &env::current_dir()
        .unwrap_or(PathBuf::from("."))
        .join(APP)
        .to_string_lossy()
    ) {
      return;
    }
    if !install(&exe_dir, app_dir) {
      return;
    }
  }

  // 3. 安装完成（或本来就存在）：提供 WebUI、TUI、命令行 三个按钮，默认 3 秒后进入 WebUI
  let text = "{} 秒后启动 WebUI";
  let choice = optionbox_countdown(
    dialog::Icon::Info,
    "启动程序",
    &format!("即将启动 {APP}"),
    Some(text.replace("{}", "3").as_str()),
    LAUNCH_OPTIONS,
    Some(DEFAULT_LAUNCH_INDEX), // 默认按钮 = WebUI（回车/确定）
    true,
    3,                    // 倒计时 3 秒
    DEFAULT_LAUNCH_INDEX, // 超时自动点击「WebUI」
    text,
  );
  if let Some(mode) = choice.and_then(LaunchMode::from_index) {
    if mode == LaunchMode::WebUi {
      bootstrap_webui_config(app_dir);
    }
    start_msys2_shell(&exe_dir, mode.shell_script(), app_dir);
  }
}

/// 生成密码学随机字节（Windows BCryptGenRandom）
fn random_bytes<const N: usize>() -> Result<[u8; N]> {
  let mut buf = [0u8; N];
  let status = unsafe {
    BCryptGenRandom(
      ptr::null_mut(),
      buf.as_mut_ptr(),
      buf.len() as u32,
      BCRYPT_USE_SYSTEM_PREFERRED_RNG,
    )
  };
  if status == 0 {
    Ok(buf)
  } else {
    Err(Error::other(format!(
      "BCryptGenRandom failed with NTSTATUS 0x{status:08X}"
    )))
  }
}

/// 生成 16 字节小写十六进制访问令牌
fn generate_access_token() -> Result<String> {
  let bytes = random_bytes::<16>()?;
  let mut hex = String::with_capacity(32);
  for b in bytes {
    hex.push_str(&format!("{b:02x}"));
  }
  Ok(hex)
}

/// 生成 Crockford Base32 编码的 26 位 ULID（48-bit 毫秒时间戳 + 80-bit 随机熵）
fn generate_ulid() -> Result<String> {
  let ms = SystemTime::now()
    .duration_since(UNIX_EPOCH)
    .unwrap_or_default()
    .as_millis() as u64;
  let rand_part = random_bytes::<10>()?;
  let mut bytes = [0u8; 16];
  bytes[0] = ((ms >> 40) & 0xFF) as u8;
  bytes[1] = ((ms >> 32) & 0xFF) as u8;
  bytes[2] = ((ms >> 24) & 0xFF) as u8;
  bytes[3] = ((ms >> 16) & 0xFF) as u8;
  bytes[4] = ((ms >> 8) & 0xFF) as u8;
  bytes[5] = (ms & 0xFF) as u8;
  bytes[6..16].copy_from_slice(&rand_part);

  let mut out = String::with_capacity(26);
  let mut bit_buf: u32 = 0;
  let mut bit_len: u32 = 0;
  for (i, &b) in bytes.iter().enumerate() {
    if i == 0 {
      // 前 128-bit 对齐到 130-bit（左侧补 2 位 0）
      bit_buf = u32::from(b);
      bit_len = 10;
    } else {
      bit_buf = (bit_buf << 8) | u32::from(b);
      bit_len += 8;
    }
    while bit_len >= 5 {
      bit_len -= 5;
      let idx = ((bit_buf >> bit_len) & 0x1F) as usize;
      out.push(CROCKFORD_BASE32[idx] as char);
    }
  }
  Ok(out)
}

/// 将可选组件安装失败信息追加写入 Philia/Log/install.log
fn append_install_log(app_dir: &Path, message: &str) {
  let log_dir = app_dir.join("Log");
  if fs::create_dir_all(&log_dir).is_err() {
    return;
  }
  let log_path = log_dir.join("install.log");
  let ts = SystemTime::now()
    .duration_since(UNIX_EPOCH)
    .unwrap_or_default()
    .as_secs();
  if let Ok(mut file) = OpenOptions::new().create(true).append(true).open(log_path) {
    let _ = writeln!(file, "[{ts}] {message}");
  }
}

/// 若已安装 Philia-WebUI 且尚未存在配置，则使用原生 Rust 写入默认 Project/WebUI/config.yml
fn bootstrap_webui_config(app_dir: &Path) {
  let webui_pkg = app_dir.join("plugin").join(WEBUI_APP).join("package.json");
  if !webui_pkg.exists() {
    return;
  }
  let canonical_cfg = app_dir.join("Project").join("WebUI").join("config.yml");
  let legacy_cfg = app_dir
    .join("Project")
    .join("App")
    .join("WebUI")
    .join("config.yml");
  if canonical_cfg.exists() || legacy_cfg.exists() {
    return;
  }
  let (Ok(id), Ok(token)) = (generate_ulid(), generate_access_token()) else {
    append_install_log(
      app_dir,
      "Failed to generate random credentials for WebUI config.yml",
    );
    return;
  };
  if let Some(parent) = canonical_cfg.parent()
    && let Err(e) = fs::create_dir_all(parent)
  {
    append_install_log(app_dir, &format!("Failed to create WebUI config dir: {e}"));
    return;
  }
  let yaml = format!(
    "id: {id}\nname: Philia-WebUI\nhost: 127.0.0.1\nport: 2530\naccess_token: {token}\ntrust_proxy: false\nauto_restart: true\n"
  );
  if let Err(e) = fs::write(&canonical_cfg, yaml) {
    append_install_log(app_dir, &format!("Failed to write WebUI config.yml: {e}"));
  }
}

/// 安装流程：选源 → 仅使用用户所选源克隆 Philia 与依赖 → 可选克隆 Philia-WebUI 并引导配置 → 失败可重试/换源
fn install(exe_dir: &Path, app_dir: &Path) -> bool {
  loop {
    let src = option!(
      dialog::Icon::Info,
      "安装",
      "选择仓库源",
      "国内推荐 Gitee，国外推荐 GitHub",
      SOURCES
    );
    let Some(idx) = src else { return false }; // 取消选择 → 放弃安装

    let repo = REPOS[idx];
    // 先克隆核心仓库与可选 WebUI 插件，再统一执行 workspace `pnpm i` 安装全部依赖
    let install_cmd = format!(
      "git clone --depth 1 -b '{BRANCH}' '{repo}/{OWNER}/{APP}' '{APP}' && (git clone --depth 1 -b '{BRANCH}' '{repo}/{OWNER}/{WEBUI_APP}' '{APP}/plugin/{WEBUI_APP}' || rm -rf '{APP}/plugin/{WEBUI_APP}') && cd '{APP}' && pnpm i; CODE=$?; [ $CODE -eq 0 ] && exit 0; echo -n '安装失败！按回车键退出...'; read; exit $CODE"
    );

    let err = match run_msys2_shell(exe_dir, &install_cmd) {
      Ok(()) => {
        if app_dir.exists() {
          if app_dir
            .join("plugin")
            .join(WEBUI_APP)
            .join("package.json")
            .exists()
          {
            bootstrap_webui_config(app_dir);
          } else {
            append_install_log(
              app_dir,
              &format!("{WEBUI_APP} clone failed from {repo}/{OWNER}/{WEBUI_APP}"),
            );
          }
          return true;
        } else {
          Error::new(
            ErrorKind::NotFound,
            format!("命令执行完成，但 {APP} 文件夹不存在"),
          )
        }
      }
      Err(err) => {
        if app_dir.exists() {
          let _ = fs::remove_dir_all(app_dir);
        }
        err
      }
    };

    if retry!("安装失败", "安装失败，是否重试？", &err.to_string()) {
      continue;
    } else {
      return false;
    }
  }
}

/// 运行 MSYS2 Shell
fn run_msys2_shell(exe_dir: &Path, script: &str) -> Result<()> {
  Command::new("cmd")
    .args([
      "/c",
      &exe_dir.join("msys2_shell.cmd").to_string_lossy(),
      "-ucrt64",
      "-here",
      "-defterm",
      "-no-start",
      "-c",
      script,
    ])
    .creation_flags(CREATE_NEW_CONSOLE)
    .status()
    .and_then(|s| {
      if s.success() {
        Ok(())
      } else {
        Err(Error::new(
          ErrorKind::Interrupted,
          format!("进程退出码 {}", s.code().unwrap_or(0)),
        ))
      }
    })
}

/// 启动 MSYS2 Shell（不等待退出）
fn start_msys2_shell(exe_dir: &Path, script: &str, cwd: &Path) -> bool {
  if let Err(e) = Command::new("cmd")
    .args([
      "/c",
      &exe_dir.join("msys2_shell.cmd").to_string_lossy(),
      "-ucrt64",
      "-here",
      "-c",
      script,
    ])
    .creation_flags(CREATE_NO_WINDOW)
    .current_dir(cwd)
    .status()
    .and_then(|s| {
      if s.success() {
        Ok(())
      } else {
        Err(Error::new(
          ErrorKind::Interrupted,
          format!("进程退出码 {}", s.code().unwrap_or(0)),
        ))
      }
    })
  {
    ok!(
      dialog::Icon::Error,
      "执行失败",
      &format!("无法执行 {script}"),
      &e.to_string()
    );
    false
  } else {
    true
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  #[test]
  fn launch_options_expose_three_buttons_and_default_to_webui() {
    assert_eq!(LAUNCH_OPTIONS, &["WebUI", "TUI", "命令行"]);
    assert_eq!(DEFAULT_LAUNCH_INDEX, 0);
    assert_eq!(
      LaunchMode::from_index(DEFAULT_LAUNCH_INDEX),
      Some(LaunchMode::WebUi)
    );
    assert_eq!(LaunchMode::from_index(1), Some(LaunchMode::Tui));
    assert_eq!(LaunchMode::from_index(2), Some(LaunchMode::Cli));
    assert_eq!(LaunchMode::from_index(3), None);
  }

  #[test]
  fn launch_mode_scripts_match_expected_commands_without_double_quotes() {
    assert!(
      LaunchMode::WebUi
        .shell_script()
        .contains("node . webui --open")
    );
    assert!(LaunchMode::Tui.shell_script().contains("node . tui"));
    assert_eq!(LaunchMode::Cli.shell_script(), "fish");
    for mode in [LaunchMode::WebUi, LaunchMode::Tui, LaunchMode::Cli] {
      assert!(
        !mode.shell_script().contains('"'),
        "{mode:?} 脚本不应包含双引号"
      );
    }
  }
}
