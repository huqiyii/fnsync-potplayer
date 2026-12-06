# FnSync for PotPlayer

PotPlayer 的原生播放统计扩展：在 Windows 上用 PotPlayer 直接播放 NAS（SMB）中的视频时，自动与**飞牛影视**双向同步观看进度。

- **原生运行**：以 PotPlayer 扩展形式在进程内运行，无需常驻后台程序。
- **自动续播**：打开影片时自动读取飞牛影视的续播位置并跳转。
- **实时同步**：播放中定时上报进度，暂停、快进/快退、关片或播完时自动提交。

## 使用前提

- **64 位 PotPlayer**（`PotPlayerMini64.exe` 或 `PotPlayer64.exe`）
- **飞牛影视 HTTPS 地址**（可带端口，例如 `https://nas.example.com:5667`）
- 通过 **SMB 映射盘**或 **UNC 网络路径**（`\\NAS\...`）直接打开已入库的视频，且与手机/网页端使用同一飞牛账号

## 快速安装

1. **下载仓库**：`git clone` 或点击 GitHub 页面的 **Code → Download ZIP**，下载后先**全部解压缩**。
2. **运行安装脚本**：双击根目录下的 [Install-FnSync.cmd](Install-FnSync.cmd)，按提示完成以下操作：
   - 选择 64 位 PotPlayer 目录（自动识别常见安装位置；便携版可手动输入目录或 exe 路径）。
   - 完全退出 PotPlayer（含系统托盘）；若安装在 `Program Files` 等目录，在弹窗中允许管理员权限。
   - 依次填写飞牛影视 **HTTPS 地址**、**账号**、**密码**（输入时不显示）以及**视频路径前缀**。
   - 选择运行模式：直接投入使用选 **1 正式同步**；首次想先核对匹配结果可选 **2 预览**。
3. **在 PotPlayer 中启用**：打开 PotPlayer，按 **F5 → 扩展功能 → 播放统计**，勾选 **FnSync** 即可。

### 视频路径前缀怎么填？

填写 PotPlayer 打开视频时看到的共享根目录路径：

| PotPlayer 打开的文件路径 | 路径前缀（`source_prefix`） |
| --- | --- |
| `Z:\电视剧\第01集.mp4`（Z 盘对应共享根目录） | `Z:\` |
| `Y:\电影\片名.mp4`（只同步 Y 盘的电影目录） | `Y:\电影\` |
| `\\NAS\影视\电视剧\第01集.mp4`（直接通过网络路径打开） | `\\NAS\影视\` |

> [!TIP]
> **升级插件**：重新运行 `Install-FnSync.cmd`，提示已有 `FnSync.json` 时直接回车即可保留原配置、仅更新插件文件。

<details>
<summary><strong>手动安装（不使用安装脚本）</strong></summary>

1. **定位 PotPlayer 目录**：找到包含 `PotPlayerMini64.exe` 或 `PotPlayer64.exe` 的目录（默认通常在 `C:\Program Files\DAUM\PotPlayer`；也可右键桌面快捷方式 → **打开文件所在的位置**）。
2. **复制插件文件**：完全退出 PotPlayer，将本仓库根目录的 `Extension` 文件夹复制到 PotPlayer 目录下与现有目录合并（升级时覆盖同名文件；如提示权限不足点**继续**）。确认最终目录结构如下（注意不要出现 `Extension\Extension`）：

```text
PotPlayer\
├─ PotPlayerMini64.exe
└─ Extension\
   ├─ Lib\
   │  └─ FnSyncSeek.dll
   └─ Playback\
      └─ Statistics\
         ├─ PlaybackStatistics - FnSync.as
         └─ FnSync.example.json
```

3. **创建配置文件**：在 `Extension\Playback\Statistics\` 中复制 `FnSync.example.json` 并重命名为 `FnSync.json`（建议开启资源管理器的 **查看 → 显示 → 文件扩展名**，避免误存为 `.json.txt`）。
4. **填写配置**：参考下方[配置说明](#配置说明)编辑 `FnSync.json`。若因权限无法直接保存，可先复制到桌面修改后再覆盖回去。
5. **启用扩展**：重启 PotPlayer，进入 **F5 → 扩展功能 → 播放统计**，勾选 **FnSync**。

</details>

## 验证与排查

- **正式模式验证**：从共享目录播放一段已入库视频，播放约 15 秒或暂停后，用同一账号在飞牛影视手机端/网页端查看续播位置是否同步。
- **预览模式切换**：预览模式下打开视频，待首次影视库索引完成后，日志中出现 `Preview match` 即可核对匹配路径和位置。确认无误后，将 `FnSync.json` 中的 `dry_run` 和 `debug` 改为 `false`（或重跑安装脚本选正式同步），完全退出并重启 PotPlayer。
- **日志排查**：将 `FnSync.json` 中的 `debug` 改为 `true` 并重启 PotPlayer，会自动打开控制台窗口查看运行日志（排查完成后改回 `false` 关闭）：
  - `Synced`：飞牛影视已成功接收本次进度上报。
  - `Restored`：PotPlayer 已自动跳转到飞牛影视的远端续播位置。
  - `Preview match`：预览模式下成功匹配到媒体库中的条目。

## 配置说明

配置文件位于 `PotPlayer\Extension\Playback\Statistics\FnSync.json`。手动编辑 JSON 时，路径中的反斜杠（`\`）和密码中的 `"`、`\` 需按 JSON 规则转义（如 `Z:\\`）。

> [!NOTE]
> `FnSync.json` 中包含你的明文密码，仅保存在本机，请勿分享或提交到仓库。

| 配置项 | 默认值 | 说明 |
| --- | --- | --- |
| `server_url` | 必填 | 飞牛影视 HTTPS 地址，填到端口即可，不要附带网页路径（如 `https://nas.example.com:5667`）。 |
| `username` | 必填 | 飞牛影视登录账号。 |
| `password` | 必填 | 飞牛影视原始登录密码。 |
| `source_prefix` | 必填 | PotPlayer 打开视频的根路径前缀，末尾须带路径分隔符（如 `Z:\\` 或 `\\\\NAS\\影视\\`）。 |
| `nas_root` | `""` | 可选。填该共享在 NAS 上的绝对路径（如 `/vol1/1000/影视`）时按完整路径精确匹配；留空则按相对路径匹配并跳过重名项。 |
| `dry_run` | `true`（示例） | 预览模式开关。`true` 仅测试匹配不实际同步/跳转；正式使用需设为 `false`。 |
| `debug` | `false` | 设为 `true` 时打开 AngelScript 日志控制台，用于排查问题。 |
| `restore_remote` | `true` | 打开影片时自动读取飞牛影视的续播进度并跳转。 |
| `sync_on_seek` | `true` | 检测到明显快进/快退时提前触发上报。 |

## 同步机制

- **定时与事件上报**：正常播放时约每 15 秒上报一次；暂停、关闭视频或播完时立即提交。
- **拖动合并上报**：明显快进/快退后会在下一次进度回调时上报，短时间连续拖动会自动合并。
- **续播优先级**：打开影片后先尝试恢复远端续播位置；若在等待期间手动拖动了进度条，以手动位置为准。
- **媒体库索引**：首次匹配时会自动索引影视库，请稍候片刻。

## 自行构建跳转模块

仓库已内置编译好的 64 位 [`FnSyncSeek.dll`](Extension/Lib/FnSyncSeek.dll)。如需从源码自行构建（AngelScript 扩展位于 [`Extension/Playback/Statistics`](Extension/Playback/Statistics)，跳转模块源码位于 [`Source/FnSyncSeek.c`](Source/FnSyncSeek.c)），可在 Visual Studio 的 **x64 Native Tools Command Prompt** 中于仓库根目录执行：

```bat
cl /nologo /O2 /LD /W4 /Fe:Extension\Lib\FnSyncSeek.dll Source\FnSyncSeek.c user32.lib kernel32.lib
```

## 参考资料

- 播放回调：[PotPlayer AngelScript 开发参考](https://github.com/frostnotfall/BilibiliPotPlayer/wiki/PotPlayer-AngelScript-%E5%BC%80%E5%8F%91%E5%8F%82%E8%80%83)
- 飞牛接口：[影视客户端接口说明](https://github.com/jimboo7339/fntv_danmu_all/blob/main/doc/%E9%A3%9E%E7%89%9B%E5%BD%B1%E8%A7%86API%E6%96%87%E6%A1%A3.md)、[nas-tools 飞牛客户端](https://github.com/TonyLiooo/nas-tools/blob/master/app/mediaserver/client/feiniu.py)
