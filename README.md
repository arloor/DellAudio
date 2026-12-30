# DellAudio

在 Mac 上用键盘音量键、静音键和控制中心调节 **DELL U2723QE 或 U2725QE** 的声音。默认情况下，在 macOS 里选中绑定的戴尔，DellAudio 会自动切到对应的虚拟声卡。切到耳机就停止，再选回来时恢复上次的音量和静音状态。

<p align="center">
  <img src="docs/connected.png" width="31%" alt="菜单栏面板，已连接戴尔，示例音量 38%">
  <img src="docs/waiting.png" width="31%" alt="等待原显示器重连">
  <img src="docs/muted.png" width="31%" alt="媒体已静音，保留上次音量">
</p>

这是面向 Apple Silicon 的独立 macOS 实验项目。安装器或首次本机构建会自动识别一台受支持的 DisplayPort 显示器，按实际型号命名虚拟声卡，并绑定该设备的 Core Audio UID。上图由 AppKit 测试使用 U2723QE 示例数据生成。只想了解原理、编译或测音质，可以直接运行离线测试。

## 从 GitHub 安装和更新

在 [Releases](https://github.com/arloor/DellAudio/releases) 下载 `DellAudio-macos-arm64.dmg`，双击 **DellAudio Installer**。支持 macOS 14.4 及以上，目标 Mac 不需要 Xcode 或 Python。若系统提示无法验证未公证应用，请点「完成」，再到「系统设置 → 隐私与安全性」点「仍要打开」。确认安装后会请求管理员授权，可能短暂中断音频。

菜单栏 → **应用更新** 可检查版本、选择稳定版或 Alpha、切换 GitHub 下载线路。默认定时检查并下载校验，**不会静默替换驱动**。升级前请保持原显示器在线、打开登录项，将仍使用 DellAudio 的媒体或提示音切到其他设备。点「退出并安装」，在安装器中确认升级。

菜单栏 → **卸载…** 可移除整套组件，不需要原 DMG 或联网。先将媒体和提示音切到其他设备，再确认退出和管理员授权。默认清除应用数据，也可勾选「保留个人设置」。卸载会重启 Core Audio，请避开会议和录音。

[安装、升级与卸载](docs/installation.md) · [版本与发版命令](docs/release.md)

## 从离线测试开始

在 Apple Silicon Mac 的本地图形会话中，使用 Xcode 命令行工具提供的 Clang、Swift、Python 3 和 macOS SDK。以普通用户运行。

```sh
git clone https://github.com/arloor/DellAudio.git
cd DellAudio
make offline-check
make response
make daily-check
make update-check
```

| 命令 | 验证内容 |
| --- | --- |
| `make offline-check` | 虚拟驱动宿主、共享缓冲区、音量与静音、时钟漂移、路由和端到端内存输出 |
| `make response` | 用实际重采样器和增益代码测量频响、数字衰减和拟合残差 |
| `make daily-check` | 用虚拟设备标识构建真实组件，测试私有 XPC、签名、模拟 AUHAL、菜单、重连、安装回滚及卸载重试 |
| `make update-check` | 模拟 GitHub 分页、通道、镜像回退、缓存篡改与更新窗口 |

这四项均不需要显示器或第三方音频软件，不安装驱动，不改变系统路由，也不播放音频。测试构建不能通过安装检查。所有构建目录、设备绑定、临时密钥和测试日志都在被 Git 忽略的 `build/` 下。请勿分享这个目录。

[安装前提、首次启用和卸载](docs/installation.md) · [音质测量与测试范围](docs/validation.md) · [Apple 示例来源](Vendor/AppleNullAudio/ORIGIN.md)

## 从源码在本机使用

接好显示器后执行 `make local-check` 和 `make preflight`，再按[安装说明](docs/installation.md)操作。安装时可以继续使用耳机，无需更改内置扬声器、系统提示音或麦克风。安装可能重启 Core Audio，短暂中断音频。

安装和启动时保留当前输出。如果已经在用戴尔直出，请在 macOS 声音设置中选择 **DELL U2723QE (DellAudio)** 或对应的 U2725QE。首次以 **5% 音量**自动转发，不需要打开菜单或播放测试音。如果媒体正在播放，选中后就可能听到声音。

## 日常使用

- 菜单栏的 **自动接管戴尔显示器** 默认开启。通过控制中心、菜单栏或声音设置新选中原戴尔，或拔掉耳机后 macOS 切到原戴尔，都会触发接管。关闭开关不会切换当前输出，之后需手动选择带 `(DellAudio)` 的设备。
- **选择物理戴尔到接管完成之间，可能短暂以未经衰减的音量直出。** 建议先调低音箱音量，或直接选择虚拟声卡。播放器应使用系统默认输出；在应用内指定物理设备会绕过软件音量。
- 用键盘、控制中心或菜单栏调音量。音量为零和静音分别保存。提示音可单独选择设备，此时不受 DellAudio 的音量和静音控制。
- 菜单会显示系统提示音实际使用的设备。耳机、内置扬声器等独立输出会显示设备名，可点 **声音设置…** 更改。若 macOS 已将提示音直接送到戴尔，转发时可关闭 **系统提示音直通戴尔** 将提示音切回 DellAudio。
- 从 DellAudio 开启提示音直通后，媒体非零且未静音时，提示音绕过软件衰减，可能很响。静音或音量归零后，提示音暂时切回虚拟设备。这个保护不适用于在 macOS 里直接指定的物理输出。已开始的提示音可能继续播放，应用自行播放的声音仍可能走媒体通道。
- 失去目标设备时停止转发。同名的另一台显示器、内置扬声器或耳机不能替代绑定的设备。如果 macOS 切到了其他输出，显示器重连也不会抢回。主动暂停后，需从菜单恢复。
- **停止并退出** 会保留静音的虚拟输出。需要恢复硬件直出时，先关闭音箱，再确认 **恢复戴尔直出…**。此操作会关闭自动接管。硬件直出不受 DellAudio 音量控制。

## 工作原理

```text
应用和系统混音 → DellAudio HAL 插件 → 共享环形缓冲区 → Agent → AUHAL → 绑定的戴尔显示器
```

[驱动](Driver/) 提供 48 kHz、双声道、Float32 虚拟输出和原生音量控件。[Broker](Broker/) 在 XPC 会话中核对身份并协调共享内存映射。音频样本直接从驱动传给 Agent。[菜单栏程序](Daily/) 管理设备变化、用户选择、登录项和输出恢复，不参与逐帧处理。

[Agent](Live/) 使用 [音频引擎](Engine/) 补偿虚拟设备与物理设备之间的时钟偏差。它只施加一次音量增益，输出前复核设备绑定和静音状态。原始数据经重采样和数字衰减后会改变。实测结果和局限见[验证说明](docs/validation.md)。

## 代码来源

HAL 插件部分代码改编自 Apple NullAudio 示例。原始文件、版权声明和许可条款见 [Vendor/AppleNullAudio](Vendor/AppleNullAudio/)。该示例的许可仅对应其适用代码。本仓库未为其他代码指定授权许可。
