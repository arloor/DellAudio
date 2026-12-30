# Apple 示例来源

上游为 Apple 的 [Creating an Audio Server Driver Plug-in](https://developer.apple.com/documentation/coreaudio/creating-an-audio-server-driver-plug-in)，[固定下载地址](https://docs-assets.developer.apple.com/published/430ad6501f6f/CreatingAnAudioServerDriverPlugIn.zip)。本地重新取得的 ZIP 的 SHA-256 为 `860334dfa9e83f2afb749a890ca5a79fc7d3d572d4e116ff9242bec458be4cb0`，与实施计划给出的值一致。版权及使用条件见 [LICENSE.txt](LICENSE.txt)。

仅保留以下四个原始文件，各自的散列见 [SHA256SUMS](SHA256SUMS)。未解包示例仓库元数据、脚本或 Xcode 工程。构建不联网；保留本地压缩包缓存时会同时检查整包摘要与四个文件的逐字节一致性。压缩包变化需复核差异，不自动更新。

| 上游 | 本工程处理 |
|---|---|
| NullAudio.c | [DellAudio.c](../../Driver/DellAudio.c) 保留并重命名示例入口签名、COM 表及其指针层级。重写工厂校验、引用计数、属性读写、宿主通知、时钟和 WriteMix 路径，删除 Box、输入、选择器、可变采样率及空写实现。源码原件不参与链接 |
| NullAudio-Info.plist | [Info.plist](../../Driver/Info.plist) 固化可执行文件和标识符，替换工厂 UUID，保留 SDK 插件类型 UUID，声明唯一的后续 Broker 入口 |
| LICENSE.txt | 原样保留，并随本地驱动放进 Contents/Resources |
| README.md | 仅为上游说明。其中安装等操作不属于本工程的离线工作流 |

共享协议、身份校验、引擎、路由策略、测试和脚本由本工程另行实现。默认离线构建不启用真实控制连接。单机构建通过 `DA_LIVE` 启用驱动桥接，物理输出由独立 Agent 负责。
