# Pon! 维护笔记

## 模块分工

| 目录 | 主要职责 | 易回归的边界 |
| --- | --- | --- |
| `App` | 生命周期、接管旧工具、偏好、菜单栏、登录项、软件更新 | 启动失败时保留设置入口，监听失效时交还旧工具 |
| `Input` | 键盘、修饰键拖动、原生点击回放、串行窗口更新 | 不截取普通鼠标移动，按键和松手顺序不能颠倒 |
| `Tiling` | 吸附、岛、配对、联动、换位、撤销 | 真正落位前再次核对窗口，同一次操作合并为一组 |
| `Mission` | 同屏焦点历史、原生调度中心、选择与关闭 | 只在对象唯一且仍被指向时执行，保持系统原生行为 |
| `Settings` | 设置与交互预览、快捷键录制、权限引导 | 关闭窗口后停止演示并解除临时监听 |
| `Shared` | 屏幕坐标、窗口编号、AX 操作和系统可选接口 | AX 和 WindowServer 可能在不同帧报告变化 |
| `Lab` | 实机回放、画面检查、教程视频 | 仅 Debug / Lab 编译，正式应用不包含 |

侧栏有八个入口。概览展示自由拖放、智能平铺、调度中心 Plus，偏好设置包括快捷键、应用例外、通用、关于 Pon!。整段演示播放完后开放交互，功能页可点播具体动作。默认值和依赖见[设置清单](SettingsInventory.md)。

## 关键取舍

- 菜单栏左右键共用 `NSStatusItem.menu`。打开时按进程和窗口编号绑定目标，延迟执行前核实操作编号。更新可用时置顶显示更新入口。手动退出走 `confirmPullQuit()`，不改变系统注销、安装升级和服务交还流程。

- 「调度中心 Plus」的 `commandTab` 控制按窗切换和原生调度中心增强。`smartQuickSwitch` 默认优先找被挡住的同屏窗口。轻按快切，按住 ⌘ 达 180 毫秒进入调度中心。自动聚焦独立。窗口景深由 `depthStrength` 控制，默认 1。设为 0 时跳过壁纸合成，保留独立的图标、四角标记和蓝色遮罩。
- 系统坐标统一以主屏左上角为原点，按显示器 ID 区分屏幕。分屏使用可用区域，边缘命中使用整屏。进入调度中心前保存可用区域，避免 Dock 暂时隐藏改变分割线。
- 普通拖动在系统收到事件后旁观。按下时先记录可见窗口和层级，后台读取辅助功能信息。确认窗口发生位移后才出现提示，选中文本不会触发。新按下、切换屏幕、暂停和授权变化会取消过时查询。
- 自由拖放根据 `dragModifiers` 匹配完整组合，默认 Control。按住组合并按下鼠标左键时，立即将命中的窗口置前。未超过拖动阈值就松手时，将原始点击回送给原应用。中央移动在串行队列合并更新。独立缩放先核对可见窗边的进程和窗口编号，在原鼠标事件中把按下、拖动和松开的位置映射到窗边（内移 2 点）或角（内移 5 点）。手势开始前无法核实时沿用辅助功能缩放。原生按下送出后不再切换缩放方式。Esc 与鼠标松手共用事件端口，避免不同队列在同一帧中逆序到达。普通快捷键仍由独立键盘监听处理。
- 等待分隔条时，首个移动唤起一次检查，75 毫秒后读取最新位置。其间暂时关闭这条只读的移动通知。调度中心刚开始切换时立即恢复逐次响应。如果无法使用该接口，保留 AppKit 的全局观察。
- 分隔条显示后定期复核接缝。白条中心在指针所在可见段的 38%～62% 跟随，两侧各有 8% 停留区。仅已绘制白条的圆角范围可起拖，空白处保持鼠标穿透。超出 30%～70% 立即撤掉点击区域。三窗主把手使用相同的激活范围，固定居中。悬停和移动缩放提示共用可反向的淡入淡出，关闭动效时立即显隐。按住已显示的白条时只核对原分屏窗口，不因接缝其他位置的遮挡变化取消。拖动仅更新预览，松手后才按当前最小尺寸调整一次。按下后锁定沿接缝的抓取位置，只用垂直接缝的位移调整窗口比例。拖动和松开使用事件自身的坐标，防止后续鼠标移动改变松手位置。
- 对开启增强辅助功能的窗口，在每次更新与 Esc 还原期间临时关闭系统的异步几何动画，随即恢复原状态。取消后的下一次反向缩放必须保持原对角锚定。
- 窗口操作以进程号和窗口编号匹配，不用标题或相似位置替代。单窗吸附可直接使用已确认的 AX 元素。对关闭和退出操作，指针、窗口、进程和调度中心状态必须再次匹配。
- 一次拖动、连续补位或接缝调整有独立编号。后续手势会使异步校正失效。不同空格可以连续选择，正在落位的候选不能重复选择。多窗摆放先检查全组，每次写入后复核，失败时尝试回滚。
- 原生拖窗确认移动后或自由拖放中央移动时，在当前显示器顶部中央弹出小岛，靠近展开，离开折叠，松手消失。入口使用屏幕完整坐标，布局格与右端撤回位于菜单栏及摄像头安全区下方，跨屏重新判定。岛内不计时，撤回移入即高亮，松手执行。贴边和交换仍为 220 毫秒，切换或中断清零。布局格移入即预览，松手落位，离开后可重新选择。撤回先核对按下时的整组历史与松手后的窗口身份，直接回到上次布局前的位置。交换面板被源窗遮住时，按窗口编号异步确认完整露出后才开放该目标。在已激活的胶囊内松手后，只复核选定窗口和屏幕，不再检查胶囊上方的遮挡。入口和选格区内暂停贴边及交换，顶部其他区域保留贴边铺满。灵动岛分屏固定展示五组共 12 格，最左侧为铺满单格，无补位。
- 强调色落点沿连续曲线移动，快速反向从当前速度接续。真实命中框独立于光效。岛的阴影由 Core Animation 根据明确轮廓合成。九宫格、分隔条、灵动岛分屏的格子和水滴使用可复用的 Core Animation 图层，避免反复分配大尺寸位图。动画结束后停止定时器，系统「减少动态效果」优先于应用偏好。
- 同一应用有多个候选时，后台按进程读取一轮可见窗口的标题，只显示与本次候选编号匹配的不同标题。取图失败仍可按图标和文字选择。面板结束时取消查询，窗口标题和预览都不落盘。
- 旧工具接管只处理已知的本机安装路径和服务标签。同次开机保存被暂停项目清单，异常终止后可恢复。正常退出先停监听并清空写入，再交还旧工具。不写 Hammerspoon 配置、LaunchAgent、系统隐私数据库或其他窗口管理器的选项。

## 多语言与兼容升级

SwiftPM 产品与可执行文件名为 Pull。源码沿用 `Sources/WindowIsle` 目录，减少对已有脚本和历史索引的影响。常规应用包从 `Bundle.main` 加载语言，SwiftPM 开发构建从 `Bundle.module` 读取同一套资源。开发语言为英语。语义键的第一段是对应的表名，包括 `app`、`gestures` 与 `settings`。新增文案需要同步编辑全部支持的 .lproj 目录。命令、窗口和设置页用稳定 ID 关联。旧偏好的中文枚举值仅用于兼容存储。

- 选择国际化语言时遵循 macOS 应用语言优先级。开发时用 `-AppleLanguages '(en)'` 或 `-AppleLanguages '(zh-Hans)'` 作为进程参数，无需修改系统偏好。
- 首次迁移读取旧域中的 Pull 偏好，再考虑 1.0 旧键。已有的 Pull 数据优先，旧版 `Pull.layouts.v1` 原样保留，运行时不再解析或应用。不迁移旧工具的运行清单、接管、登录或欢迎页状态。
- `swift Scripts/DrawIcon.swift` 将 Faces.svg 以两倍分辨率渲染后缩至 1024 像素，生成图标前景，并从 AppIcon.png 生成旧工具链使用的 ICNS。Xcode 26 及以上打包时编译 AppIcon.icon。设置、关于与引导共用透明底 BrandMark.png（源文件 BrandMark.svg），状态栏使用单色 MenuBar.svg。Pon! 黄用于选中底色与预览，正文和图符使用高对比色。用户选择其他强调色时保留其选择。

## 仓库维护

日常改动遵循[贡献指南](../CONTRIBUTING.md)。PR 的 `Swift tests` 保留原检查名，使用 Xcode 27 构建应用并检查独立验收程序能否编译。按改动做针对性验证，不维护常驻单元测试套件。不要给外部 PR 提供签名凭据、桌面权限或自托管的个人 Mac。正式打包在确认过的提交上单独进行。

合并自己提交的 PR 时，先确认仓库的 `git config --local user.email` 是本人 GitHub 隐私邮箱。GitHub 合并时可能使用账户邮箱，可用 `gh pr merge <编号> --squash --author-email "$(git config --local user.email)" --match-head-commit <已验证的提交哈希>` 指定邮箱和已检查的版本。合并外部 PR 时保留贡献者身份。

根目录的 [LICENSE](../LICENSE) 随应用一起打包。发布时从验证过的 `main` 提交创建 `vX.Y.Z` 标签，再用该标签创建 GitHub Release。支持更新的正式包默认联网检查，自动下载安装默认关闭。应用本地签名与更新的 Ed25519 验签分开。首次安装和不带更新器的旧版需手动安装，打包、验签和上传要求见[更新发布](Updates.md)。

主分支保护模板在 [main.json](../.github/rulesets/main.json)。文件本身不会启用保护。仓库支持规则集后，确认 PR 中的 `Swift tests` 已通过，再到 Settings → Rules → Rulesets 导入 JSON。确认仅匹配 `main`、状态为 Active、审批人数为 0，并要求通过该检查。修改 CI 任务名称时同步更新线上规则和模板。

## 本机签名

普通构建会检查已安装的 Pon!。若安装版沿用原本地证书，保留该标识和签名。新环境的默认标识为 `local.zuozhi.Pull`，证书名为 `Zuozhi Local Signing`。可用 `PULL_SIGN_IDENTITY`、`PULL_BUNDLE_ID` 和 `PULL_OUTPUT_ROOT` 分别指定身份、应用标识和输出根目录。指定身份时同时显式给出对应标识。

`Scripts/create-signing-identity.sh` 仅在新的本地开发机上按需创建一次证书，不修改信任设置。密钥保留在登录钥匙串中。首次使用新密钥可能需要本人在系统钥匙串弹窗中确认。切勿记录密码或将密钥纳入 Git。

明确准备切换且本人在 Mac 旁时运行 `Scripts/install.sh --switch-signing`。脚本核验旧签名，先构建并通过 LaunchServices 预检新身份。在新应用取得辅助功能与输入监听之前不会停止现有版本。新身份缺权限时会从 signature-preflight 目录启动独立向导。它只检查权限，不接管窗口。取消或未明确继续时保留原版。系统要求重启时，可以授权后重新执行切换命令。缩略图依赖额外的屏幕录制权限，可不授权。安装前备份并在安装后再检查一次权限。切换成功后用正式安装版的 `--setup` 接续缩略图授权，引导结束后打开设置概览。

## 构建和验证

```sh
# 检查脚本、正式构建和签名，默认不操作桌面
Scripts/verify.sh

# 从 LaunchServices 检查正式应用自身能否读写窗口和建立监听
result="$(mktemp)"
open -n -g -W --stdout "$result" "$PWD/out/release/Pull.app" --args --check-access
cat "$result"
unlink "$result"

# 桌面套件会投递事件。先退出已安装的 Pon!，保证桌面解锁且无人操作
Scripts/verify.sh --live

# 单独重跑一类
Scripts/check-live.sh --isolate --interface
Scripts/check-live.sh --isolate --multi
Scripts/check-live.sh --isolate --visuals --stress-resize
Scripts/check-live.sh --isolate --system-input --stress-chords
PULL_TEST_MODE=lab Scripts/check-live.sh --isolate --system-input --benchmark --queued-release

# 以下两项在正式版已运行时单独执行。第一项也会操作桌面
Scripts/verify-installed.sh --live
Scripts/measure-idle.sh 60
```

`--isolate` 只在验收时临时暂停冲突的原工具。窗口测试先核实两个测试包的身份，仅接受本次新启动的客户端。启用 `--system-input` 会操作当前桌面的光标和组合键，不应在办公中或其他 GUI 测试同时运行时使用。测试客户端在宿主意外退出后自动关闭。独立的 `--preview-fixtures` 仅在需要测试系统缩略图时使用。

安装包独立测试需要一块至少 1321 × 851 点的屏幕和默认的拖动、吸附、间距、分隔条及切窗设置。测试进程不导入产品代码，通过系统事件、辅助功能和窗口服务验证结果。它只在确认测试窗口和指针位置后按下鼠标。运行时可能产生临时的窗口撤销记录，重启 Pon! 后清空。资源读取使用两次单调计数的差值。CPU 以单个核心为 100%，使用 Mach 时基换算。把处理器包空闲唤醒和中断唤醒分开看，不能直接把 top 的累计 IDLEW 读成频率。

## 概览与首页动图

`OverviewPage` 与三个功能页共用 `MiniDesktop`，使用示例窗口。页面关闭或不可见时停止播放。滑杆拖动期间只把草稿值传给预览，松手再提交偏好，避免反复重配输入监听。

[首页](../README.md)沿用 [Scripts/Media/export.sh](../Scripts/Media/export.sh) 导出的示例动图，文件位于 `Documentation/Media`。平铺把手示例可用 `Scripts/Media/export.sh resize-together` 重新生成。

## 重建双语离线指南（旧版流程）

以下保留旧版导出步骤，未按新版页面复验。[历史验证记录](Verification.md)只对应所列版本。

以下命令使用原生示例视图和测试数据，离屏模式不获取真实桌面，也不激活窗口。开发演示构建使用临时签名，仅用于本地导出。需要 ffmpeg、ffprobe 与 Python 3。安装 cwebp 后会尝试无损压缩画面。

```sh
mkdir -p out
for lang in zh-Hans en; do
    Scripts/showcase.sh "$PWD/out/Pull-$lang.mp4" "$lang"
    out/tour/debug/Pull.app/Contents/MacOS/Pull -AppleLanguages "($lang)" \
        --gallery "$PWD/out/gallery/$lang" --offscreen
done
Scripts/setup-guide.sh zh-Hans out/Setup-zh-Hans.mp4
Scripts/setup-guide.sh en out/Setup-en.mp4 --night
python3 Scripts/Guide/export.py --setup out/Setup-zh-Hans.mp4 --setup-en out/Setup-en.mp4 --gallery out/gallery/zh-Hans --movie out/Pull-zh-Hans.mp4 \
    --gallery-en out/gallery/en --movie-en out/Pull-en.mp4 --output out/Pull.html
```

只在运行中临时保留直接访问窗口的对象。定位故障时优先使用「关于 Pon! → 复制诊断」。避免记录用户键入内容、窗口标题或屏幕截图。

## 原型来源和阅读记录

三个原项目都以创建本项目时实际工作区为准。MissionTab 使用当时含本地改动的工作区，保留原生概览、暖光与按键行为。Cursor Resize 以当前 AX 版本的固定锚点和反向收缩逻辑为基线。EdgeIsland 以 0.5.1 的四组分屏、补位、间距和多窗分隔条为基线。

- [Apple 窗口平铺](https://support.apple.com/guide/mac-help/tile-app-windows-mchlef287e5d/27/mac/27)、[Rectangle Pro 吸附区域](https://rectangleapp.com/pro/docs/snap-areas/) 和 [Wins 更新记录](https://wins.cool/changelog) 用于比较边缘命中、普通拖动与工具冲突。
- [Apple 设置页指南](https://developer.apple.com/design/human-interface-guidelines/settings) 和 [菜单栏指南](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar) 用于区分即时操作和持久设置。[SwiftUI Expert 技能](https://github.com/AvdLee/SwiftUI-Agent-Skill/blob/main/skills/swiftui-expert-skill/SKILL.md) 用于复核状态与渲染范围。
- [WWDC23 动效与弹簧](https://developer.apple.com/videos/play/wwdc2023/10158/) 和[用户提供的动效参考](https://x.com/maxinspo/status/2133112662493904933)启发了中途改向、弧线水滴和点阵落光。实际实现为原生绘制，不包含原视频素材。
- [辅助功能消息超时](https://developer.apple.com/documentation/applicationservices/1459345-axuielementsetmessagingtimeout) 用于限制慢响应客户端的影响。[Apple TN3127 签名要求](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements) 用于核实这次本地升级的身份连续性。
- [Hammerspoon 的 WindowManager 兼容性讨论](https://github.com/Hammerspoon/hammerspoon/issues/3897) 与 [Spaces 实现](https://github.com/Hammerspoon/hammerspoon/blob/master/extensions/spaces/spaces.lua) 用于交叉检查系统调度中心入口和兼容性。
