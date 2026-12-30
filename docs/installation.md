# 本机构建与恢复

[返回首页](../README.md) · [验证记录](validation.md)

**若已安装 DellAudio，请直接使用菜单栏。** 这里的脚本仅支持首次安装，不会覆盖已有版本。旧版专用的升级凭据和迁移包没有随源码发布。测试用的 `make daily-check` 也不会生成可安装候选。

## 安装前提

以下条件是当前实现的边界。任何一项不符，建议只运行[离线验证](../README.md)。

- 使用 Apple Silicon Mac，在本机前台登录的普通用户下编译。应用声明最低 macOS 14，仅在一套 macOS 环境中做过开发测试。依赖系统 SDK、Xcode 命令行工具和本机签名工具。
- 只有一台满足条件的 **DELL U2725QE**。Core Audio 将它识别为 DisplayPort 输出，48 kHz、双声道、单个输出流、无输入流。显示器的 UID 首次打包时在本地固定。
- `/Applications/eqMac.app` 正常运行，默认媒体输出是 **DELL U2725QE (eqMac)**，系统提示音输出是原戴尔。保留运行中的 [DellAudioRestore](https://github.com/arloor/DellAudioRestore) 和其用户登录项。不要删除或替换这两个旧程序，程序需要核对文件摘要、签名和进程身份。
- 内置输出已处于音量为零且静音的状态。输入设备在打包和安装期间保持一致。安装器不会替用户调节内置设备。
- 用户的 `~/Applications`、`~/Library/LaunchAgents` 和 `~/Library/Application Support` 已存在，属于当前用户，且不允许其他用户写入。没有旧 DellAudio 驱动、系统服务、应用、登录项或未完成的安装状态。

## 先构建和预检

在仓库根目录以普通用户运行。首次本机构建会读取设备清单和旧程序信息，保存在私有构建目录中，随后检查生成的组件。

```sh
make local-check
make preflight
```

如果预检失败，在这里停止。不要替换设备标识、关闭签名校验或用测试包安装。保留安装用的整个源码目录和 `build/local/`，卸载时需要同一份清单及组件。

## 安装并做无声检查

**暂停所有媒体，关闭外接音箱或将功放调到最低。** 检查系统提示音情况，避开会议和录音。安装会申请管理员权限，必要时重启 Core Audio，可能短暂中断全机音频。确认条件满足后，才执行以下命令。不要用 `sudo` 启动整个脚本。

```sh
/usr/bin/python3 -B Scripts/daily.py install --confirmed-switch
```

1. 再次验证目标、旧程序、设备和安装路径，记录原路由、音量、静音和输入设备。
2. 安装签名匹配的 HAL 插件、Broker 和 Agent，检查共享内存会话、非法身份、错误协议及重复接入。此步骤不打开物理输出。
3. 通过后安装菜单栏程序及登录项。等终端提示菜单就绪。此时 eqMac 仍负责输出。
4. 点击菜单栏图标，选择 **开始静音检查**。程序暂时暂停 eqMac 和旧恢复服务，将媒体和提示音切到虚拟设备，以静音和零增益检查绑定。检查在五分钟后或绑定变化时失效。
5. 确认面板显示 **静音检查通过** 和 **0%**。保持外接音箱低音量，准备好后再由本人点击 **以 5% 音量启用**，自行播放熟悉的内容。5% 是数字增益，实际响度取决于下游设备。

检查不通过时保持媒体暂停。不要改选裸物理输出排查。若安装器正在回滚，请等待核验完成。若因设备离线、签名变化、权限取消或外部更改导致回滚中止，请保留原构建、安装记录和日志，先核实当前设备与旧程序状态。

## 日常恢复与切回

菜单程序在用户登录后运行。第一次启用成功后，只要没有主动暂停或改选其他设备，它就会尝试在原显示器回来时恢复。之前未静音且音量非零时，媒体可能继续出声。

**切回 eqMac** 会保留 DellAudio 的安装和音量记录。先暂停媒体、调低音箱，确认原戴尔在线，留意菜单中旧链路将恢复的音量。选择 **切回 eqMac 并退出** 则会一并退出菜单程序。再次使用时打开个人应用程序目录中的 DellAudio。

| 组件 | 位置 |
| --- | --- |
| 菜单栏应用 | `~/Applications/DellAudio.app` |
| 登录项 | `~/Library/LaunchAgents/com.arloor.dellaudio.daily.plist` |
| 用户状态与安装记录 | `~/Library/Application Support/DellAudio/` |
| 虚拟声卡 | `/Library/Audio/Plug-Ins/HAL/DellAudio.driver` |
| Agent、Broker 和安装回执 | `/Library/PrivilegedHelperTools/com.arloor.dellaudio/` |
| 系统服务注册 | `/Library/LaunchDaemons/com.arloor.dellaudio.broker.plist` |

## 卸载

先在菜单选择 **切回 eqMac 并退出**。确认原戴尔、eqMac 和 DellAudioRestore 均已恢复。保持媒体暂停、音箱调低，回到原安装用的源码目录执行。

```sh
/usr/bin/python3 -B Scripts/daily.py uninstall --confirmed-removal
```

卸载器需要管理员权限，会检查回执、文件和路由，必要时重启 Core Audio。它会保留 eqMac、DellAudioRestore 和本机私有历史记录。请勿通过手动删除应用、驱动或状态文件卸载。
