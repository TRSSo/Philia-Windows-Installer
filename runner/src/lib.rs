use std::{ffi::OsStr, os::windows::ffi::OsStrExt};

/// 图形界面对话框（TaskDialog 封装）
pub mod dialog;
pub mod dialog_countdown;

/// 构建镜像回退顺序（优先使用用户所选源，随后依次回退 GitHub 与 Gitee 并去重）
pub fn resolve_mirror_order<'a>(primary: &'a str, fallbacks: &[&'a str]) -> Vec<&'a str> {
  let mut ordered = Vec::with_capacity(1 + fallbacks.len());
  ordered.push(primary);
  for &candidate in fallbacks {
    if !ordered.contains(&candidate) {
      ordered.push(candidate);
    }
  }
  ordered
}

/// 生成 MSYS2 安装脚本：支持多镜像克隆回退、临时目录原子切换、WebUI 失败日志记录与默认配置初始化
pub fn build_msys2_install_script(
  primary_repo: &str,
  owner: &str,
  app: &str,
  branch: &str,
) -> String {
  let mirrors = resolve_mirror_order(primary_repo, &["https://github.com", "https://gitee.com"]);
  let quoted_mirrors = mirrors
    .iter()
    .map(|m| format!("'{m}'"))
    .collect::<Vec<_>>()
    .join(" ");
  format!(
    "#!/usr/bin/env bash\n\
set -e\n\
MIRRORS=({quoted_mirrors})\n\
clone_with_fallback() {{\n\
  local repo=\"$1\"\n\
  local dest=\"$2\"\n\
  local branch=\"$3\"\n\
  local tmp_dest=\"${{dest}}.cloning\"\n\
  for host in \"${{MIRRORS[@]}}\"; do\n\
    echo \"尝试从 ${{host}}/{owner}/${{repo}} 克隆 (分支: ${{branch}})...\"\n\
    rm -rf \"$tmp_dest\"\n\
    if git clone --depth 1 -b \"$branch\" \"${{host}}/{owner}/${{repo}}\" \"$tmp_dest\"; then\n\
      rm -rf \"$dest\"\n\
      mkdir -p \"$(dirname \"$dest\")\"\n\
      mv \"$tmp_dest\" \"$dest\"\n\
      return 0\n\
    fi\n\
    rm -rf \"$tmp_dest\"\n\
  done\n\
  return 1\n\
}}\n\
clone_with_fallback \"{app}\" \"{app}\" \"{branch}\"\n\
if ! clone_with_fallback \"Philia-WebUI\" \"{app}/plugin/Philia-WebUI\" \"{branch}\"; then\n\
  echo \"警告: 所有镜像均无法克隆 Philia-WebUI，已保留现有目录并记录日志。\" >&2\n\
  mkdir -p \"{app}/Log\"\n\
  echo \"[$(date -Iseconds)] Philia-WebUI clone failed on mirrors: ${{MIRRORS[*]}}\" >> \"{app}/Log/install.log\"\n\
fi\n\
cd \"{app}\"\n\
pnpm i\n\
if [ -f \"plugin/Philia-WebUI/package.json\" ] && [ ! -f \"Project/App/WebUI/config.yml\" ]; then\n\
  mkdir -p \"Project/App/WebUI\"\n\
  WEBUI_TOKEN=\"$(node -e \"process.stdout.write(require('node:crypto').randomBytes(16).toString('hex'))\")\"\n\
  cat > \"Project/App/WebUI/config.yml\" << EOF\n\
id: 01JWEBUI000000000000000000\n\
name: Philia-WebUI\n\
host: 127.0.0.1\n\
port: 2530\n\
access_token: ${{WEBUI_TOKEN}}\n\
trust_proxy: false\n\
auto_restart: true\n\
EOF\n\
fi\n"
  )
}

/// 字符串转换扩展，提供到 Windows 宽字符串的转换
pub trait StringConvert {
  /// 转换为以 NUL 结尾的 UTF-16 码元序列
  ///
  /// 内容中已有的 NUL 会被过滤掉，否则 Windows API 会在该处提前截断字符串；
  /// 非 BMP 字符会被编码为代理对。空字符串返回只含结尾 NUL 的 `[0]`。
  fn to_wide(&self) -> Vec<u16>;
}

impl StringConvert for str {
  fn to_wide(&self) -> Vec<u16> {
    self
      .encode_utf16()
      .filter(|c| *c != 0)
      .chain(std::iter::once(0))
      .collect()
  }
}

impl StringConvert for OsStr {
  fn to_wide(&self) -> Vec<u16> {
    self
      .encode_wide()
      .filter(|c| *c != 0)
      .chain(std::iter::once(0))
      .collect()
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  /// 去掉结尾的 NUL 后还原为 `String`，用于校验转换结果
  fn from_wide(wide: &[u16]) -> String {
    assert_eq!(wide.last().copied(), Some(0), "结果必须以 NUL 结尾");
    String::from_utf16(&wide[..wide.len() - 1]).unwrap()
  }

  #[test]
  fn to_wide_appends_nul_terminator() {
    assert_eq!("ab".to_wide(), vec![b'a' as u16, b'b' as u16, 0]);
  }

  #[test]
  fn to_wide_empty_string_is_only_nul() {
    assert_eq!("".to_wide(), vec![0]);
  }

  #[test]
  fn to_wide_roundtrips_text() {
    for text in ["app.exe", "C:\\路径\\file.txt", "a b", "-o"] {
      assert_eq!(from_wide(&text.to_wide()), text, "text = {text:?}");
    }
  }

  #[test]
  fn to_wide_encodes_non_bmp_as_surrogate_pair() {
    // U+1D11E 在 UTF-16 中需要两个码元
    let wide = "\u{1D11E}".to_wide();
    assert_eq!(wide, vec![0xD834, 0xDD1E, 0]);
    assert_eq!(from_wide(&wide), "\u{1D11E}");
  }

  #[test]
  fn to_wide_filters_embedded_nul() {
    // 嵌入的 NUL 会被过滤，否则 Windows API 会在此处截断字符串
    assert_eq!("a\0b".to_wide(), vec![b'a' as u16, b'b' as u16, 0]);
    assert_eq!(from_wide(&"a\0b".to_wide()), "ab");
  }

  #[test]
  fn os_str_to_wide_matches_str() {
    let text = "C:\\Program Files\\WinFsp\\bin";
    assert_eq!(OsStr::new(text).to_wide(), text.to_wide());
    assert_eq!(from_wide(&OsStr::new(text).to_wide()), text);
  }

  #[test]
  fn os_str_to_wide_empty_is_only_nul() {
    assert_eq!(OsStr::new("").to_wide(), vec![0]);
  }

  #[test]
  fn resolve_mirror_order_deduplicates_primary_and_fallbacks() {
    assert_eq!(
      resolve_mirror_order(
        "https://github.com",
        &["https://github.com", "https://gitee.com"]
      ),
      vec!["https://github.com", "https://gitee.com"]
    );
    assert_eq!(
      resolve_mirror_order(
        "https://gitcode.com",
        &["https://github.com", "https://gitee.com"]
      ),
      vec![
        "https://gitcode.com",
        "https://github.com",
        "https://gitee.com"
      ]
    );
  }

  #[test]
  fn build_msys2_install_script_includes_fallback_and_webui_bootstrap() {
    let script = build_msys2_install_script("https://gitcode.com", "TRSSo", "Philia", "lib");
    assert!(
      script.contains("MIRRORS=('https://gitcode.com' 'https://github.com' 'https://gitee.com')")
    );
    assert!(script.contains("clone_with_fallback \"Philia\" \"Philia\" \"lib\""));
    assert!(script.contains("Philia/Log/install.log"));
    assert!(script.contains("Project/App/WebUI/config.yml"));
    assert!(script.contains("access_token:"));
    assert!(script.contains("port: 2530"));
  }
}
