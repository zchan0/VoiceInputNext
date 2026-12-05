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
  - 词级时间戳停顿断句（停顿 ≥ 0.55s 且无标点时自动补逗号）
  - 标点前多余空格清理（修掉 `SpeechTranscriber` 的 ` ，` / ` ？`）
  - 中英文边界自动加空格（盘古之白，可开关）
  - 个人词典（`~/Library/Application Support/VoiceInputNext/dictionary.json`，同时用于识别前热词提示与识别后纠偏替换）
- **跨应用安全上屏**：普通 App 用瞬态剪贴板粘贴 + 原剪贴板恢复（带 `TransientType` 标记避免污染剪贴板历史工具）；8 款主流终端自动走逐字输入防 bracketed-paste 乱码；输入前自动临时切 ASCII 防中文输入法干扰。
- **防丢与体验细节**：菜单栏保留最近 10 条记录一键复制、开始/结束轻提示音、录音时自动静音媒体并在结束时还原。
- **清晰扩展口**：`SpeechEngine` 与 `TextPostProcessor` 均为独立协议，后续可按需接入第二本地引擎（如 Qwen3-ASR CoreML）或本地小模型润色。

## 构建与运行

```sh
# 跑单元测试
make test

# 构建并原地安装到 /Applications/VoiceInputNext.app（自动使用 Apple Development 证书签名以保留 TCC 权限）
make dev

# 仅构建 .build/VoiceInputNext.app
make build
```

首次运行请在「系统设置 → 隐私与安全性」中授予 **麦克风**、**语音识别** 与 **辅助功能** 权限。
