# OpenCode Go Menu Bar

一个常驻 macOS 菜单栏的小工具：状态栏只显示一个 OpenCode Go 图标，点击后以卡片面板显示
OpenCode Go 滚动/每周/每月额度，以及本机 Codex 会话中今天消耗的 OpenCode Go Tokens。

## 功能

- **状态栏仅图标**：不在状态栏塞百分比或文字，点击图标打开详情
- **额度卡片**：滚动（5 小时）、每周、每月用量百分比、状态和重置时间
- **今日 Tokens 卡片**：总量、请求次数、对话轮数、输入/缓存输入、输出/推理输出
- **缓存输入占比**：显示缓存输入占输入 Tokens 的百分比
- **自动刷新**：每 60 秒刷新一次
- **多架构安装包**：同时支持 Apple Silicon 和 Intel Mac
- **中文界面**：支持浅色/深色外观

## 安装

### 前置条件

1. macOS 14 或更新版本
2. Node.js 22 或更新版本（例如：`brew install node`）
3. 已登录 OpenCode Console：

   ```sh
   npx @opencode/console login
   ```

   如果这台 Mac 也要用 Codex 接入 OpenCode Go：

   ```sh
   npx @opencode/console setup codex
   ```

4. 若要显示“今日 Tokens”，这台 Mac 上需要用 Codex 调用过 `opencode-go/*` 模型

### 从 Release 安装

从 [Releases](https://github.com/DZROVAL/opencode-go-menubar/releases) 下载最新的
`opencode-go-menubar-installer.zip`，解压后：

- 双击 `install.command`；或
- 在终端进入解压目录后运行 `bash install.sh`

也可以直接在终端执行：

```sh
curl -L https://github.com/DZROVAL/opencode-go-menubar/releases/latest/download/opencode-go-menubar-installer.zip -o /tmp/opencode-go-menubar.zip
unzip -o /tmp/opencode-go-menubar.zip -d /tmp
bash /tmp/opencode-go-menubar-installer/install.sh
```

安装脚本会：

- 检查 Node.js 版本和 OpenCode Console 登录状态
- 安装应用到 `~/Applications/OpenCodeGoMenuBar.app`
- 安装状态脚本到 `~/Library/Application Support/OpenCodeGoMenuBar/status.mjs`
- 创建登录启动项 `~/Library/LaunchAgents/local.opencode-go-menubar.plist`
- 自动适配本机 Node.js 路径并启动应用

升级时重新运行最新 Release 的安装脚本即可。卸载可运行 `uninstall.sh` 或双击
`uninstall.command`。

## 数据口径

### 额度

读取 OpenCode Console 的 OpenCode Go 用量接口，展示滚动（5 小时）、每周、每月的用量百分比、
状态和重置时间。数据属于同一个 OpenCode Console 工作区，因此同一账号下的多台 Mac 显示一致。

### 今日 Tokens

仅统计**当前 Mac 本机** `~/.codex/sessions/YYYY/MM/DD/*.jsonl` 中当天的 Codex 会话记录：

- 只包含 `model` 以 `opencode-go/` 开头的响应
- 按每个响应的 `payload.usage` 汇总，按 `response_id` 去重
- 输入包含缓存输入；输出包含推理输出
- 缓存输入占比 = `cached_input_tokens / input_tokens`
- 不会跨 Mac 合并，也不包含其他客户端或 OpenCode 服务端账单数据

## 构建

需要 Xcode Command Line Tools：

```sh
bash scripts/build-installer.sh
```

产物位于 `dist/opencode-go-menubar-installer.zip`。

仓库推送到 `main` 或推送 `v*` 标签时，GitHub Actions 会在 macOS runner 上编译
Apple Silicon + Intel 通用版本、上传 artifact，并创建/更新对应版本的 GitHub Release。

## 隐私与声明

- 本项目为非官方工具，与 OpenCode 没有隶属关系；上游接口变化可能导致用量读取失败
- 所有凭证都保留在本机，由已有的 `opencode-console token` 流程管理
- 应用不会上传 token、凭证、提示词或代码，只请求 OpenCode Go 用量接口
- “今日 Tokens”在本地读取 Codex 会话日志并汇总，不会离开本机

## License

[MIT](LICENSE)
