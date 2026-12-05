# VoiceInputNext

极简、零第三方依赖、完全离线的 macOS 26+ 菜单栏语音输入工具。基于苹果原生 `SpeechAnalyzer`（默认 `SpeechTranscriber`，可切换 `DictationTranscriber`）直跑 Apple Neural Engine，常驻内存 ~8–15 MB。

## 交互方式

- **按住 `Fn`（≥ 0.35s）说话，松手即上屏**：适合 1~2 句快速输入。
- **轻点 `Fn`（< 0.35s）进入长录模式**：胶囊状态点变绿，再次按 `Fn` 结束并上屏。
- **按 `Esc` 取消**：录音中随时取消，不写入任何文字。
- **`Fn + 其他键` 自动放行**：按 `Fn+Delete`、`Fn+方向键`、`Fn+F1..F12` 不会误触发录音。

## 核心特性

- **100% 本地苹果原生模型**：通过系统共享语音资产在 ANE 上运行，无云端上传、无额外大模型打包。
- **第 1 层零延迟后处理**：
  - 词级时间戳停顿断句（默认停顿 ≥ 0.90s 且子句 ≥ 3 字且无标点时自动补逗号，菜单支持 0.65s / 0.90s / 1.20s 或关闭）
  - 标点前多余空格清理（修掉 `SpeechTranscriber` 的 ` ，` / ` ？`）
  - 中英文边界自动加空格（盘古之白，可开关）
  - 个人词典（`~/Library/Application Support/VoiceInputNext/dictionary.json`，同时用于识别前热词提示与识别后纠偏替换）
- **跨应用安全上屏**：普通 App 用瞬态剪贴板粘贴 + 原剪贴板恢复（带 `TransientType` 标记避免污染剪贴板历史工具）；8 款主流终端自动走逐字输入防 bracketed-paste 乱码；输入前自动临时切 ASCII 防中文输入法干扰。
- **隐私与防丢**：菜单栏可选保留最近 10 条本地记录（关闭后立即清除并删除 `history.json`）、不录存音频、无任何云端上传或统计埋点；内置开始/结束轻提示音、录音时自动静音媒体并在结束时还原。
- **清晰扩展口**：`SpeechEngine` 与 `TextPostProcessor` 均为独立协议，后续可按需接入第二本地引擎（如 Qwen3-ASR CoreML）或本地小模型润色。

## 构建、打包与发版

```sh
# 跑单元测试
make test

# 构建并原地安装到 /Applications/VoiceInputNext.app（自动使用 Apple Development 证书签名以保留 TCC 权限）
make dev

# 仅构建 .build/VoiceInputNext.app
make build

# 打包分发产物（dist/VoiceInputNext-<version>-arm64.{dmg,zip} + SHA256SUMS.txt）
make package

# 带 Developer ID 签名 + Hardened Runtime + Apple 公证发版（需预先配置证书与 NOTARY_PROFILE）
NOTARY_PROFILE="your-notary-profile" make release
```

### GitHub Actions 自动发版

仓库已配置 [release.yml](.github/workflows/release.yml)（绑定 `scripts/package.sh`）与 [ci.yml](.github/workflows/ci.yml)：

1. **打 tag 自动发版**：推送 `v*` 标签后自动在 `macos-26` 上运行测试、打包 `.dmg` / `.zip` / `SHA256SUMS.txt` 并发布到 GitHub Releases：
   ```sh
   git tag v0.1.0
   git push origin v0.1.0
   ```
2. **手动触发**：也可以在 GitHub 仓库的 **Actions → Release → Run workflow** 中直接填入版本号触发发版。
3. **可选签名与公证（预留口子）**：默认无需任何 Secrets（自动走 Ad-hoc 签名并在 Release Notes 中附 `xattr -cr` 说明）；后续若配置以下 Repository Secrets，工作流会自动切换为 Developer ID 签名与 Apple 公证：
   - `DEVELOPER_ID_CERT_BASE64`（`.p12` 证书的 base64）
   - `DEVELOPER_ID_CERT_PASSWORD`（`.p12` 导出密码）
   - `APPLE_ID` / `APPLE_TEAM_ID` / `APPLE_APP_PASSWORD`（用于 `xcrun notarytool` 公证）

> 若分发的是未公证构建，其他 Mac 首次打开时如遇 Gatekeeper 提示，可在终端运行：
> `xattr -cr /Applications/VoiceInputNext.app`

首次运行请在「系统设置 → 隐私与安全性」中授予 **麦克风**、**语音识别** 与 **辅助功能** 权限（菜单栏「权限状态」可随时查看并直达对应设置页）。
