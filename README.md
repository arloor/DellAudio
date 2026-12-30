# DellAudio

在 Mac 上用键盘音量键、静音键和控制中心调节 **DELL U2725QE** 的声音。DellAudio 把应用的立体声送到这台显示器，在 KVM 切回、显示器重连或重新登录时，尝试恢复上次的音量和静音状态。

<p align="center">
  <img src="docs/connected.png" width="31%" alt="菜单栏面板，已连接戴尔，示例音量 38%">
  <img src="docs/waiting.png" width="31%" alt="等待原显示器重连">
  <img src="docs/muted.png" width="31%" alt="首次静音检查通过，等待用户确认">
</p>

这是为特定桌面环境编写的 macOS 实验项目，只提供源码和本机构建脚本。上图由 AppKit 测试使用示例数据生成。**实机目标为 Apple Silicon 和 DELL U2725QE**。支持独立安装，也能接管已有的 eqMac 环境。[DellAudioRestore](https://github.com/arloor/DellAudioRestore) 是可选组件。只想了解原理、编译或测音质，可以直接运行离线测试。

## 从离线测试开始

在 Apple Silicon Mac 的本地图形会话中，使用 Xcode 命令行工具提供的 Clang、Swift、Python 3 和 macOS SDK。以普通用户运行。

```sh
git clone https://github.com/arloor/DellAudio.git
cd DellAudio
make offline-check
make response
make daily-check
```

| 命令 | 验证内容 |
| --- | --- |
| `make offline-check` | 虚拟驱动宿主、共享缓冲区、音量与静音、时钟漂移、路由和端到端内存输出 |
| `make response` | 用实际重采样器和增益代码测量频响、数字衰减和拟合残差 |
| `make daily-check` | 用虚拟设备标识构建真实组件，测试私有 XPC、签名、模拟 AUHAL、菜单、重连和安装回滚 |

这三项均不需要显示器或 eqMac，不安装驱动，不改变系统路由，也不播放音频。测试构建不能通过安装检查。所有构建目录、设备绑定、临时密钥和测试日志都在被 Git 忽略的 `build/` 下。请勿分享这个目录。

[安装前提、首次启用和卸载](docs/installation.md) · [音质测量与测试范围](docs/validation.md) · [Apple 示例来源](Vendor/AppleNullAudio/ORIGIN.md)

## 日常使用

- 让浏览器、音乐播放器和视频播放器使用系统默认输出 **DELL U2725QE (DellAudio)**。直接选择不带后缀的物理设备会绕过软件音量。
- 用键盘、控制中心或菜单栏调音量。音量为零和静音分别保存。默认情况下，媒体与系统提示音都经过虚拟声卡。
- **系统提示音直通戴尔** 需要确认后开启。媒体非零且未静音时，系统提示音绕过软件衰减，可能很响。静音或音量归零后，提示音切回虚拟设备。切换存在时间差，已开始的提示音可能继续播放。应用自行播放的声音仍可能走媒体通道。
- 失去目标设备时停止转发。同名的另一台显示器、内置扬声器或耳机不能替代绑定的设备。手动选择其他输出后，应用会让出控制。
- 装有已验证的 eqMac 时，可选择 **退出 eqMac…** 释放旧进程，或点 **切回 eqMac** 恢复旧输出。切换前暂停媒体、关闭音箱。菜单会显示旧链路将恢复的音量。
- 独立使用时，**停止并退出** 会保留静音的虚拟输出。需要恢复硬件直出时，先关闭音箱，再确认 **恢复戴尔直出…**。硬件直出不受 DellAudio 音量控制。

## 工作原理

```text
应用和系统混音 → DellAudio HAL 插件 → 共享环形缓冲区 → Agent → AUHAL → 绑定的 U2725QE
```

[驱动](Driver/) 提供 48 kHz、双声道、Float32 虚拟输出和原生音量控件。[Broker](Broker/) 在 XPC 会话中核对身份并协调共享内存映射。音频样本直接从驱动传给 Agent。[菜单栏程序](Daily/) 管理设备变化、用户选择、登录项和旧程序交接，不参与逐帧处理。

[Agent](Live/) 使用 [音频引擎](Engine/) 补偿虚拟设备与物理设备之间的时钟偏差。它只施加一次音量增益，输出前复核设备绑定和静音状态。原始数据经重采样和数字衰减后会改变。实测结果和局限见[验证说明](docs/validation.md)。

## 代码来源

HAL 插件部分代码改编自 Apple NullAudio 示例。原始文件、版权声明和许可条款见 [Vendor/AppleNullAudio](Vendor/AppleNullAudio/)。该示例的许可仅对应其适用代码。本仓库未为其他代码指定授权许可。
