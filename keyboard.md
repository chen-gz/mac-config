# 预设快捷键与别名配置 (Preset Keybindings & Aliases)

本文件整理了当前系统配置中预置的快捷键（Helix, Tmux）以及 Fish Shell 别名。

## 1. Tmux 面板与导航快捷键 (Tmux Window & Pane Navigation)

配置文件: [tmux.nix](file:///Users/guangzong/.config/nix-darwin/modules/tmux.nix)

| 快捷键 (Keybinding) | 执行动作 (Action) | 说明 (Description) |
| --- | --- | --- |
| `Ctrl + a` (`C-a`) | tmux 前缀键 (Prefix Key) | 替换了默认的 `Ctrl + b`；再次按 `Ctrl + a` 可发送前缀本身 |
| `Prefix` + `h` | 选择左侧面板 (`select-pane -L`) | 方向导航（类 Vim） |
| `Prefix` + `j` | 选择下方面板 (`select-pane -D`) | 方向导航（类 Vim） |
| `Prefix` + `k` | 选择上方面板 (`select-pane -U`) | 方向导航（类 Vim） |
| `Prefix` + `l` | 选择右侧面板 (`select-pane -R`) | 方向导航（类 Vim） |
| `Ctrl + h` | 直接选择左侧面板 | 无需前缀键，直接切换面板 |
| `Ctrl + j` | 直接选择下方面板 | 无需前缀键，直接切换面板 |
| `Ctrl + k` | 直接选择上方面板 | 无需前缀键，直接切换面板 |
| `Ctrl + l` | 直接选择右侧面板 | 无需前缀键，直接切换面板 |

---

## 2. Helix 文本编辑器快捷键 (Helix Editor)

配置文件: [helix.nix](file:///Users/guangzong/.config/nix-darwin/modules/helix.nix)

| 模式 (Mode) | 快捷键 (Keybinding) | 执行动作 (Action) | 说明 (Description) |
| --- | --- | --- | --- |
| **Normal (普通模式)** | `q` | `:quit` | 快速退出编辑器 |
| **Insert (编辑模式)** | `jj` | `normal_mode` | 快速返回普通模式 |
| | `jk` | `normal_mode` | 快速返回普通模式 |

---

## 3. Fish 命令行别名与快捷指令 (Fish Shell Aliases & Functions)

配置文件: [fish.nix](file:///Users/guangzong/.config/nix-darwin/modules/fish.nix) 和 [guangzong.nix](file:///Users/guangzong/.config/nix-darwin/guangzong.nix)

| 快捷指令 (Alias/Func) | 映射命令 (Mapped Command) | 说明 (Description) |
| --- | --- | --- |
| `ls` | `eza --icons --git` | 使用 modern ls (eza) 展示图标和 Git 状态 |
| `cat` | `bat` | 使用带语法高亮的 bat 替代 cat |
| `vi` | `hx` | 默认编辑器使用 Helix |
| `lg` | `lazygit` | 启动 Lazygit TUI |
| `lj` | `lazyjj` | 启动 Lazyjj TUI |
| `y` (函数) | `yazi` with directory memory | 退出 yazi 时自动 cd 到最后浏览的目录 |
| `nixconf` | `cd ~/.config/nix-darwin` | 快速进入 nix-darwin 配置目录 |
| `top` | `btop` | 使用 btop 系统监控工具 |
| `jq` | `jql` | 使用 jql 工具处理 json |
| `df` | `duf` | 更好的磁盘空间展示工具 |
| `du` | `dust` | 更好的目录空间分析工具 |
| `hexdump` | `hexyl` | hex 预览工具 |
| `dr` | `devenv tasks run` | 运行 devenv 任务 |
| `ds` | `devenv shell` | 进入 devenv 开发环境 |
| `gpgrestart` | `gpg-connect-agent reloadagent /bye` | 重载本地 `gpg-agent`（SSH 转发会话下跳过） |
| `dcgen` | `devenv eval devcontainer.settings \| jq '"devcontainer.settings"' > .devcontainer.json` | 导出并生成 devcontainer 配置文件 |
| `gg_update` | `~/.config/nix-darwin/zig-out/bin/bootstrap update && ~/.config/nix-darwin/zig-out/bin/bootstrap deploy <hostname>` | 更新并部署当前 Mac 配置 |
| `gg_deploy` | `~/.config/nix-darwin/zig-out/bin/bootstrap deploy <hostname>` | 部署当前 Mac 配置 |
| `gg_clean` | `~/.config/nix-darwin/zig-out/bin/bootstrap clean` | 清理配置编译残留 |

---

## 4. Fish & FZF 辅助快捷键 (Fish Shell & FZF Helper Keys)

这些是 Fish Shell 与 FZF 工具链提供的开箱即用快捷键：

| 快捷键 (Keybinding) | 来源 (Source) | 执行动作 (Action) | 说明 (Description) |
| --- | --- | --- | --- |
| `Alt + c` | FZF | 模糊搜索并进入子目录 (`fzf-cd-widget`) | 快速跳转目录 |
| `Alt + l` | Fish | 列出当前或光标所在目录内容 | 相当于快速执行 `ls` 预览 |
| `Alt + d` | Fish | 删除下一个单词 / 预览历史目录 | 输入内容时删除光标后的下一个单词；输入为空时列出最近访问过的目录历史 |
| `Ctrl + r` | FZF | 模糊搜索并执行历史命令 | 查找以前输入过的命令 |
| `Ctrl + t` | FZF | 模糊搜索并向当前命令行插入文件路径 | 快速插入文件名/路径 |
