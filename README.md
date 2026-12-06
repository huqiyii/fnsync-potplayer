# FnSync for PotPlayer

FnSync 是 PotPlayer 的原生播放统计扩展，可在 Windows 上直接播放 SMB 共享中的视频，并与飞牛影视同步观看进度。扩展在 PotPlayer 进程内运行。

## 安装

适用于支持「扩展功能 → 播放统计」的 64 位 PotPlayer，已在 1.7.23172 上验证。视频需要加入飞牛影视媒体库，并能由同一个账号通过 SMB 读取。

1. 下载并解压仓库，将其中的 `Extension` 合并到 PotPlayer 安装目录。
2. 把 `Extension\Playback\Statistics\FnSync.example.json` 复制为同目录下的 `FnSync.json`。
3. 编辑 `FnSync.json`，填写飞牛影视的 HTTPS 地址、账号、密码和 SMB 路径前缀。密码保存在本机配置文件里，请勿把该文件提交到仓库。
4. 重启 PotPlayer，打开 **F5 → 扩展功能 → 播放统计**，勾选 **FnSync**。
5. 首次验证时保留 `dry_run: true`，临时把 `debug` 设为 `true`。打开共享中的视频，看到 `Preview match` 并核对文件和进度后，把 `dry_run` 改为 `false` 并重启。调试完成后可把 `debug` 改回 `false`，避免弹出控制台。

如果 HTTPS 证书有警告，请先给飞牛影视部署对应域名的可信证书。

## 配置

| 配置项 | 用法 |
| --- | --- |
| `server_url` | 飞牛影视的 HTTPS 地址，填写域名和端口。 |
| `username`、`password` | 平时登录飞牛影视的账号和密码。 |
| `source_prefix` | PotPlayer 打开视频时看到的根路径，默认 `Z:\\`。也可使用 SMB UNC 路径，JSON 中的反斜杠需要转义。 |
| `nas_root` | 可选。填写该共享对应的 NAS 绝对目录后，插件会匹配完整路径。留空时按相对路径匹配，并跳过重名项目。 |
| `dry_run` | 默认为 `true`，只验证匹配和远端位置。设为 `false` 后才会上报和跳转。 |
| `debug` | 设为 `true` 可打开 AngelScript 控制台查看日志。 |
| `restore_remote` | 默认开启。打开同一段媒体时，读取飞牛保存的续播位置。 |
| `sync_on_seek` | 默认开启。在进度回调中检测到明显跳转时提前上报。 |

## 同步行为

- 正常播放约每 15 秒上报一次，暂停、关片或播完时也会提交。飞牛接受进度后，日志显示 `Synced`。
- 明显快进或快退后，在下一次播放器进度回调时安排上报。短时间内连续拖动会合并。
- 打开影片后，先尝试恢复飞牛的续播记录。自动跳转成功时日志显示 `Restored`；等待期间手动跳转时使用你选的位置。
- 首次匹配需要索引影视库。播放器和手机需使用同一个飞牛影视账号。

## 构建跳转模块

AngelScript 源码位于 [播放统计扩展目录](Extension/Playback/Statistics)，64 位跳转模块源码位于 [`Source/FnSyncSeek.c`](Source/FnSyncSeek.c)。仓库附有构建好的 DLL，也可在 Visual Studio 的 **x64 Native Tools Command Prompt** 中从仓库根目录构建：

```bat
cl /nologo /O2 /LD /W4 /Fe:Extension\Lib\FnSyncSeek.dll Source\FnSyncSeek.c user32.lib kernel32.lib
```

播放回调参考 [PotPlayer AngelScript 开发参考](https://github.com/frostnotfall/BilibiliPotPlayer/wiki/PotPlayer-AngelScript-%E5%BC%80%E5%8F%91%E5%8F%82%E8%80%83)。飞牛接口参考 [影视客户端接口说明](https://github.com/jimboo7339/fntv_danmu_all/blob/main/doc/%E9%A3%9E%E7%89%9B%E5%BD%B1%E8%A7%86API%E6%96%87%E6%A1%A3.md)和 [nas-tools 飞牛客户端](https://github.com/TonyLiooo/nas-tools/blob/master/app/mediaserver/client/feiniu.py)。
