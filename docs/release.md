# macOS 本地发版

普通推送不发版。`VERSION` 是唯一版本源，只接受 `X.Y.Z` 或 `X.Y.Z-alpha.N`（N 从 1 开始）。单平台使用 `v<版本>` 注释标签。Alpha 为预发布，不更新 Latest；正式版显式标记 Latest。转正是一次新的正式发布，不能复用或改写 Alpha。

## 预演和打包

在 Apple Silicon Mac 的前台登录会话中运行。构建机需 Xcode 命令行工具、Git 和 `uv`，后者为安装器创建隔离的 Python 3.12 + PyInstaller 环境。首次构建可能需要网络。发布还需 `gh` 已登录且有 `arloor/DellAudio` 写权限。

```sh
make release-dry-run
/usr/bin/python3 -B Scripts/release.py --dry-run --version 0.1.0-alpha.2
make package-installer
```

仅打包不会安装、改版本、打标签或推送。`build/distribution/<版本>/` 只发布三份文件：`DellAudio-macos-arm64.dmg`（手动安装）、`DellAudio-macos-arm64.zip`（应用内更新）、`SHA256SUMS`。其余 `build` 内容可能含本机资料，不可上传。开发包带 `+dev.<距离>.g<提交>[.dirty]`，只有干净且正好命中版本标签才输出纯版本。安装器和菜单程序均支持 `-V` 和 `--version`。

## 正式执行发布操作

先提交并核对所有待发布改动。以下命令会写入远端，需明确授权后执行。首次发布当前 `VERSION` 时省略 `--version`；推进版本时指定完整新版本号。`--notes` 必填，稳定版说明应覆盖自上一稳定版以来的变化。

```sh
/usr/bin/python3 -B Scripts/release.py --publish --notes '本次更新内容'
```

脚本要求干净的 `main` 和指定的 GitHub origin。检查远端标签和 Release，按需只提交 `VERSION`，运行 `offline-check`、`daily-check` 和 `update-check`，打注释标签，构建并复验安装器、摘要和真实 ZIP 解包，最后原子推送 main 和标签并用 `gh release create` 发布。已有远端标签或 Release 会阻止重发。若推送已完成但发布失败，先核对远端、标签对应提交和本次产物，不要删标签或覆盖 Release。

## 信任与验证边界

- 公开模板不包含发布者的登录身份、显示器 UID 或驱动凭据。安装器使用 `Live/Enrollment.h` 声明的固定数据区，在本机分别绑定 Agent、Broker 和驱动，按依赖顺序重签名。菜单程序的本机参数在签名覆盖的 Info.plist 内。仅 Broker 和驱动共享随机凭据。
- 本机绑定时先把只读检查器和 `Uninstall.app` 放入菜单程序的 `Contents/Helpers/`，再签名并绑定整条链。二进制安装复用当前安装器的单文件运行时；源码安装使用随包脚本和系统 Python。安装记录另存清单原始字节，卸载按系统回执校验，提权脚本不从用户目录运行程序。
- GitHub Releases 元数据和官方资产的 `digest` 是更新来源。客户端分页筛选本平台可用 ZIP、版本、预发布标识和通道；不把 API 请求、鉴权信息或带查询参数的 URL 交给镜像。安装前再次校验文件大小、SHA-256、安装器签名、标识及版本。临时签名不等于 Apple 公证，也不防范发布账号本身被入侵。
- `make update-check` 使用模拟网络；`build/UpdateTests <ZIP> <版本>` 可额外做真实暂存与双型号自检，不执行管理员事务。发布前还应在测试机核验首次 Gatekeeper 放行、授权、真实硬件升级、异常回滚与卸载。
- DMG 布局与背景生成脚本改编自 Tuka，许可见 [Tuka-LICENSE.txt](../Scripts/Tuka-LICENSE.txt)。
