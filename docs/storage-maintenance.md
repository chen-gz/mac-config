# 外部存储与媒体栈能耗维护规范 (Storage & Media Stack Maintenance)

本文档记录 macOS (`gg-mac-mini`) 上外部企业级机械硬盘阵列（`/Volumes/extdisk`）的电源管理、媒体栈服务优化、备份运维与 SMART 监控维护规范。

---

## 1. 硬件拓扑与优化目标

* **硬件配置**：
  * 两块 **14TB WD Red Pro 7200 RPM** 企业级机械硬盘。
  * 通过双盘位硬盘柜（ASMedia USB 桥接控制器）接入 Mac Mini。
  * 组成 **AppleRAID 0 (Stripe)** 逻辑阵列卷（设备标识 `/dev/disk8`，成员盘为 `/dev/disk6` 与 `/dev/disk7`），挂载于 `/Volumes/extdisk`，容量 28.0 TB。
* **维护目标**：
  * 7200 转企业级硬盘在短时间内频繁启停（Spindown / Spinup Cycling）会对马达和磁头机械结构造成疲劳磨损。
  * 配置的核心目标是**消除后台无意义的静默唤醒**，让硬盘在无主动使用时稳定进入深度休眠（Standby）；而在活跃时段给予适当的运行缓冲，避免“刚睡下几分钟又被再次唤醒”。

---

## 2. 系统层电源策略与 Spotlight 屏蔽

### 2.1. 磁盘休眠时间调整为 30 分钟
* **配置位置**：[`modules/system.nix`](../modules/system.nix)
  ```nix
  power.sleep.harddisk = 30;
  ```
* **策略原理**：
  * macOS 默认的 10 分钟休眠过于激进，当应用发生相隔 15~20 分钟的微小写入时，会引起多次完整的起停循环。
  * 延长至 30 分钟后，硬盘在有间歇读写时保持连续运转，避免短时间内的二次加速起振；在真正闲置 30 分钟后切断供电停转。
* **即时生效命令**：
  ```bash
  sudo pmset -a disksleep 30
  ```

### 2.2. 彻底禁用 Spotlight 索引与扫描
* **配置位置**：[`modules/media.nix`](../modules/media.nix) 系统激活脚本中永久固化：
  ```bash
  SPOTLIGHT_DISABLED_FLAG="/var/db/.extdisk_spotlight_disabled"
  if [ ! -f "$SPOTLIGHT_DISABLED_FLAG" ]; then
    if grep -q "$EXTDISK_UUID" /etc/fstab 2>/dev/null && /sbin/mount | grep -q '/Volumes/extdisk.*nobrowse'; then
      touch "$SPOTLIGHT_DISABLED_FLAG" 2>/dev/null || true
    elif /sbin/mount | grep -q '/Volumes/extdisk'; then
      if [ ! -f "/Volumes/extdisk/.metadata_never_index" ]; then
        touch /Volumes/extdisk/.metadata_never_index 2>/dev/null || true
      fi
      /usr/bin/mdutil -i off /Volumes/extdisk >/dev/null 2>&1 || true
      touch "$SPOTLIGHT_DISABLED_FLAG" 2>/dev/null || true
    fi
  fi
  ```
* **防唤醒设计**：
  * 首次初始化时创建 `.metadata_never_index` 并执行 `mdutil -i off` 彻底关闭 Spotlight 索引。
  * 随后在系统本地写入 `/var/db/.extdisk_spotlight_disabled` 标记文件。
  * 后续每次执行 `gg_update` 部署时，直接命中标记文件判断并快速跳过，绝不向 `/Volumes/extdisk` 发起文件系统探测（`stat`）或 `mdutil` 指令，防止唤醒已休眠的机械硬盘阵列。
* **效果验证**：
  ```bash
  mdutil -s /Volumes/extdisk
  # 输出: Indexing and searching disabled. (nobrowse 挂载时可能提示 could not resolve path，均为正常屏蔽状态)
  ```

### 2.3. /etc/fstab nobrowse 挂载策略（彻底阻断 Finder 与 CacheDelete 唤醒）
* **配置位置**：[`modules/media.nix`](../modules/media.nix) 系统激活脚本中永久固化，亦可参考完整重建指南 [`docs/server-maintenance.md`](server-maintenance.md)。
* **策略原理**：
  macOS 的 `deleted` 守护进程（CacheDelete）会在前台使用 Finder 或弹窗时自动探测已挂载磁盘的可清理空间。将该卷在 `/etc/fstab` 中标记为 `nobrowse` 后，Finder 视其为后台专用卷，彻底终止针对该卷的一切缓存与容量轮询；同时 `/Volumes/extdisk` 底层文件系统正常读写，Jellyfin、Radarr、Sonarr 等完全无感知。
* **规则配置**：
  ```bash
  echo "UUID=3DF1A047-9D24-3B78-82CB-420E76C3C671 none hfs rw,auto,nobrowse 0 0" | sudo tee -a /etc/fstab
  sudo mount -u -o nobrowse /Volumes/extdisk
  ```
* **验证效果**：
  ```bash
  mount | grep extdisk
  # 输出应包含: (..., nobrowse, ...)
  ```

---

## 3. 应用层服务（Media Stack）配置规范

后台媒体服务如果开启了实时目录监控或高频定时全盘扫盘，会成为机械硬盘无法休眠或频繁唤醒的主要根源。

### 3.1. Jellyfin（媒体播放与服务器）
* **Web 控制台**：`http://localhost:8096` -> **控制台 (Dashboard)** -> **计划任务 (Scheduled Tasks)**
* **外部硬盘高频任务处理**：
  下列涉及遍历 `/Volumes/extdisk` 的任务，**自动触发器已全部移除（`Triggers: []`）**，转为纯按需模式或手动扫描：
  * **扫描媒体库 (Scan Media Library)**：已移除每 12 小时间隔触发器。
  * **媒体片段扫描 (Media Segment Scan)**：已移除每 12 小时间隔触发器。
  * **提取章节图片 (Extract Chapter Images)**：已移除每日定时触发器。
  * **生成播放预览图 (Generate Trickplay Images)**：已移除每日定时触发器。
  * **音频正常化 (Audio Normalization)**：已移除每日触发器。
  * **下载缺失字幕 / 歌词**：已移除每日触发器。
* **系统维护任务收敛**：
  清理缓存、清理日志、清理转码目录、优化数据库等不触碰外部大容量视频的任务，已统一收敛为 **每周日凌晨 03:00（`WeeklyTrigger, Sunday 03:00`）** 集中执行。

### 3.2. Radarr & Sonarr（电影与电视剧索引）
* **默认运行策略（已改为按需启停）**：
  * 在 [`modules/media.nix`](../modules/media.nix) 中将 `radarr` 与 `sonarr` 的 LaunchAgent 设为 **`RunAtLoad = false`、`KeepAlive = false`**，开机不再自动常驻后台，彻底避免硬编码的 `CheckHealthCommand`（每 6 小时）静默唤醒 `/Volumes/extdisk`。
  * 按需启停命令（定义于 [`modules/fish.nix`](../modules/fish.nix)）：
    * 启动：`radarr-start` / `sonarr-start`（同时兼容“已加载未运行”与“已卸载”两种状态）
    * 停止：`radarr-stop` / `sonarr-stop`
  * 注：`media-backup` 在两者未运行时会自动跳过 API 触发并沿用本地最近一次导出的 zip 归档；如需生成最新导出，请先启动服务后再执行 `media-backup`。
* **Web 控制台**：
  * Radarr: `http://localhost:7878`
  * Sonarr: `http://localhost:8989`
* **Media Management 设置**：
  在 **Settings -> Media Management** 中必须保持如下配置：
  * **Rescan Series / Movie Folder after Analysis**: 设为 **`Never`**（分析视频流信息后不重新扫盘）。
  * **Change File Date**: 设为 **`None`**（不修改磁盘文件属性）。
* **刷新与健康检查任务周期（实测限制与说明）**：
  * > [!WARNING]
    > 经 2026-12-18 实测确认：在 **Radarr v6.3.0.10514** 与 **Sonarr v4.0.19.2979** 中，`ScheduledTasks.Interval` 属于**代码硬编码默认值**，**每次启动时都会自动重置**，且运行时 `/api/v3/system/task` 读取内存中的默认值而非实时读取 SQLite：
    > * `CheckHealthCommand`：固定 `360` 分钟（6 小时），重启后会覆盖 SQLite 中的 `10080`。
    > * `RefreshMovieCommand`（Radarr）：固定 `1440` 分钟（24 小时）。
    > * `RefreshSeriesCommand`（Sonarr）：固定 `720` 分钟（12 小时）。
    > * 因此此前通过 `sqlite3 UPDATE` + `launchctl kickstart -k` 修改周期的做法**实际不会持久化生效**（重启即回退），仅运行时 `UPDATE` 也不会更新 API 内存调度表；目前两服务中真正持久生效的防扫盘设置是 `Config` 表中的 `rescanafterrefresh = Never`。
  * 以下是历史尝试使用的 SQLite 修改命令（留存备查，注意重启后会被覆盖）：
    ```bash
    # 注意：以下命令修改的值在执行 launchctl kickstart -k 重启后会被 Radarr/Sonarr 覆盖回默认值 (360/1440/720)
    sqlite3 "$HOME/Library/Application Support/Radarr/radarr.db" \
      "UPDATE ScheduledTasks SET Interval = 10080 WHERE TypeName IN ('NzbDrone.Core.HealthCheck.CheckHealthCommand', 'NzbDrone.Core.Movies.Commands.RefreshMovieCommand');"

    sqlite3 "$HOME/.config/Sonarr/sonarr.db" \
      "UPDATE ScheduledTasks SET Interval = 10080 WHERE TypeName IN ('NzbDrone.Core.HealthCheck.CheckHealthCommand', 'NzbDrone.Core.Tv.Commands.RefreshSeriesCommand');"
    ```

### 3.3. Bazarr（字幕同步管理）
* **状态**：**已彻底移除**。
* **原因**：Bazarr 默认每小时或每日向 Radarr/Sonarr 对比字幕并在磁盘比对视频文件，无法避免后台唤醒。目前播放端（如 Jellyfin/Infuse/PotPlayer）均具备即时在线字幕匹配能力，无需后台驻留守护进程。

---

## 4. 备份与灾备恢复流程

### 4.1. 自动化定时备份
* **执行时间**：每周日凌晨 03:00。
* **服务载体**：launchd 用户代理 `org.nixos.media-backup`。
* **备份工具**：[`backup/media.zig`](../backup/media.zig)（编译产物 `zig-out/bin/backup media`）
* **备份目标**：`${HOME}/Google Drive/My Drive/MediaStack-Backups/`
* **归档格式**：`mediastack-backup-<timestamp>.tar.gz` 及 `mediastack-backup-latest.tar.gz`
* **收敛流程（5 步 + 打包）**：
  1. `[1/5]` 通过 API 触发 Radarr 核心配置备份并提取最新 zip。
  2. `[2/5]` 通过 API 触发 Sonarr 核心配置备份并提取最新 zip。
  3. `[3/5]` 通过 API 触发 Prowlarr 核心配置备份并提取最新 zip。
  4. `[4/5]` 提取 SABnzbd 配置文件 `sabnzbd.ini`。
  5. `[5/5]` 执行 Jellyfin 在线热备（`jellyfin.db` SQLite 在线备份 + `config/` 目录）。
  6. `[打包]` 统一压缩为单一 `.tar.gz` 并同步至 Google Drive，自动轮转保留最近 30 份历史归档。

### 4.2. 手动运维指令
在终端中可直接使用 Fish Shell 内置别名：
* **立即备份媒体栈**：执行 `media-backup`（生成单一 `.tar.gz` 压缩归档至 Google Drive）
* **一键恢复媒体栈**：执行 `media-restore`（通过 [`backup/restore.zig`](../backup/restore.zig) 自动解压最新的 `mediastack-backup-latest.tar.gz` 还原配置与数据库）
* **一键全量备份**：执行 `backup-all`（顺序执行 `backup-media` 与 `backup-github`，一次性完成媒体与代码容灾）

### 4.3. GitHub 代码全量自动化镜像备份（云端压缩归档容灾）
* **执行时间**：每周日凌晨 03:05。
* **存储位置**：`~/Google Drive/My Drive/GitHub-Backups/`
* **归档格式**：`github-backup-<timestamp>.tar.gz` 及 `github-backup-latest.tar.gz`
* **服务载体**：launchd 用户代理 `org.nixos.github-backup`。
* **备份工具**：[`backup/github.zig`](../backup/github.zig)（编译产物 `zig-out/bin/backup github`）
* **能耗与存储优化**：
  * 本地增量克隆位于 `~/.local/share/github-backup/`，打包为单一 `.tar.gz` 压缩包上传至 Google Drive。
  * **彻底解除对 `/Volumes/extdisk` 外部机械硬盘的读写依赖**，代码备份不再涉及外部机械盘运转，最大限度保证外部阵列处于 Standby 深度休眠。
  * 单文件归档有效避免海量 Git 松散对象文件（Loose Objects）引发 Google Drive 客户端同步性能瓶颈。
* **安全保障**：
  * 通过 GPG 动态解密 `keys/github-token.gpg`，认证头通过 HTTP Basic Auth 动态注入内存，磁盘 `.git/config` 零明文令牌暴露。

### 4.4. GitHub 备份与恢复指令速查
```bash
# 1. 随时手动触发增量同步与打包
github-backup

# 2. 查看最新备份状态及统计报告
cat "$HOME/Google Drive/My Drive/GitHub-Backups/latest_backup.json"

# 3. 灾难恢复：解压指定代码仓库并克隆恢复
tar -xzf "$HOME/Google Drive/My Drive/GitHub-Backups/github-backup-latest.tar.gz" -C /tmp/ repos/<repo-name>.git
git clone /tmp/repos/<repo-name>.git <local-dir>

# 4. 灾难恢复：解压恢复指定 Gist
tar -xzf "$HOME/Google Drive/My Drive/GitHub-Backups/github-backup-latest.tar.gz" -C /tmp/ gists/<gist-id>.git
git clone /tmp/gists/<gist-id>.git <local-dir>
```

---

## 5. SMART 健康监控与日常巡检

### 5.1. 关键指标基准表
系统历史基准文件归档于 `logs/` 目录：
* 初始基准：[`logs/smartctl_report_20260915_1624.log`](../logs/smartctl_report_20260915_1624.log)
* 调优后基准：[`logs/smartctl_report_20260920_1211.log`](../logs/smartctl_report_20260920_1211.log)
* 持续巡检归档：[`logs/smartctl_report_20260922_1006.log`](../logs/smartctl_report_20260922_1006.log)
* 周期巡检归档：[`logs/smartctl_report_20260924_1306.log`](../logs/smartctl_report_20260924_1306.log)
* 阶段巡检归档：[`logs/smartctl_report_20260930_1300.log`](../logs/smartctl_report_20260930_1300.log)
* 历史巡检归档：[`logs/smartctl_report_20261017_1051.log`](../logs/smartctl_report_20261017_1051.log)
* 最新巡检归档：[`logs/smartctl_report_20261218_1043.log`](../logs/smartctl_report_20261218_1043.log)

日常巡检重点关注以下 SMART 属性：

| SMART ID | 属性名称 | 健康参考值 | 说明 |
| :--- | :--- | :--- | :--- |
| **04** | `Start_Stop_Count` | 关注增量速率 | 主轴启停计数。优化后理想速率为 `< 5 次/天` |
| **05** | `Reallocated_Sector_Ct` | **0** | 已重映射坏道数（必须为 0） |
| **09** | `Power_On_Hours` | - | 累计通电小时数 |
| **193** | `Load_Cycle_Count` | `< 600,000` | 磁头收起归位次数（企业盘设计寿命约 60 万次） |
| **194** | `Temperature_Celsius` | `< 55°C` | 7200 RPM 正常工作温度在 38°C ~ 50°C 之间 |
| **197** | `Current_Pending_Sector`| **0** | 待映射扇区数（必须为 0） |
| **199** | `UDMA_CRC_Error_Count` | **0** | 接口传输错误（用于排查线缆和 USB 硬盘柜接口松动） |

### 5.2. 常用巡检指令速查

```bash
# 1. 查看外部 RAID 状态是否正常在线
diskutil appleRAID list

# 2. 查看当前系统休眠参数（确认 disksleep 为 30）
pmset -g | grep disksleep

# 3. 检查是否有系统进程唤醒磁盘
pmset -g log | grep -i "disk" | tail -n 20

# 4. 实时查看外部磁盘读写活动（验证是否处于 0 I/O 休眠）
iostat -d -c 2

# 5. 查看两块硬盘的实时 SMART 关键计数
smartctl -A /dev/disk6 | grep -E "Power_On_Hours|Start_Stop_Count|Load_Cycle_Count|Temperature"
smartctl -A /dev/disk7 | grep -E "Power_On_Hours|Start_Stop_Count|Load_Cycle_Count|Temperature"
```
