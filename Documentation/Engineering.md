# 窗屿维护笔记

## 模块分工

| 目录 | 主要职责 | 易回归的边界 |
| --- | --- | --- |
| `App` | 生命周期、接管旧工具、偏好、菜单栏、登录项 | 启动失败时保留设置入口，监听失效时交还旧工具 |
| `Input` | 键盘、Control 手势、原生点击回放、串行窗口更新 | 不截取普通鼠标移动，按键和松手顺序不能颠倒 |
| `Tiling` | 吸附、岛、配对、联动、换位、收藏、撤销 | 真正落位前再次核对窗口，同一次操作合并为一组 |
| `Mission` | 同屏焦点历史、原生调度中心、选择与关闭 | 只在对象唯一且仍被指向时执行，保持系统原生行为 |
| `Settings` | 九个设置页、可交互预览、快捷键录制、权限引导 | 关闭窗口后停止演示并解除临时监听 |
| `Shared` | 屏幕坐标、窗口编号、AX 操作和系统可选接口 | AX 和 WindowServer 可能在不同帧报告变化 |
| `Lab` | 实机回放、画面检查、教程视频 | 仅 Debug / Lab 编译，正式应用不包含 |

## 关键取舍

- 系统坐标统一以主屏左上角为原点，按显示器 ID 区分屏幕。分屏使用可用区域，边缘命中使用整屏。进入调度中心前保存可用区域，避免 Dock 暂时隐藏改变分割线。
- 普通拖动在系统收到事件后旁观。按下时先记录可见窗口和层级，后台读取辅助功能信息。确认窗口发生位移后才出现提示，选中文本不会触发。新按下、切换屏幕、暂停和授权变化会取消过时查询。
- Control 按下后才启用鼠标过滤。按下而未移动时回送原事件。移动后由同一条串行队列合并窗口更新，缩放固定对侧边缘。随手岛、Tab 搭档和 Esc 与鼠标松手共用事件端口，避免不同队列在同一帧中逆序到达。普通快捷键仍由独立键盘监听处理。
- 等待分隔条时，首个移动唤起一次检查，75 毫秒后读取最新位置。其间暂时关闭这条只读的移动通知。调度中心刚开始切换时立即恢复逐次响应。如果无法使用该接口，保留 AppKit 的全局观察。拖动和松开使用事件自身的坐标，防止后续鼠标移动改变松手位置。
- 对开启增强辅助功能的窗口，在每次更新与 Esc 还原期间临时关闭系统的异步几何动画，随即恢复原状态。取消后的下一次反向缩放必须保持原对角锚定。
- 窗口操作以进程号和窗口编号匹配，不用标题或相似位置替代。单窗吸附可直接使用已确认的 AX 元素。对关闭和退出操作，指针、窗口、进程和调度中心状态必须再次匹配。
- 一次拖动、连续补位、接缝调整或收藏恢复有独立编号。后续手势会使异步校正失效。不同空格可以连续选择，正在落位的候选不能重复选择。多窗摆放先检查全组，每次写入后复核，失败时尝试回滚。
- 随手岛只在呼出时查询匹配收藏，按当时的窗口编号锁定选择。窗口移动或关闭后不得在松手阶段重新匹配其他窗口。没有收藏时保持原有四组布局和肌肉记忆。
- 蓝色落点沿连续曲线移动，快速反向从当前速度接续。真实命中框独立于光效。岛的阴影由 Core Animation 根据明确轮廓合成。九宫格、分隔条、分屏岛的格子和水滴使用可复用的 Core Animation 图层，避免反复分配大尺寸位图。收藏文字只在选择变化时更新。动画结束后停止定时器，系统「减少动态效果」优先于应用偏好。
- 同一应用有多个候选时，后台按进程读取一轮可见窗口的标题，只显示与本次候选编号匹配的不同标题。取图失败仍可按图标和文字选择。面板结束时取消查询，窗口标题和预览都不写入收藏。
- 旧工具接管只处理已知的本机安装路径和服务标签。同次开机保存被暂停项目清单，异常终止后可恢复。正常退出先停监听并清空写入，再交还旧工具。不写 Hammerspoon 配置、LaunchAgent、系统隐私数据库或其他窗口管理器的选项。

## 构建和验证

```sh
# 单元测试和正式签名，默认不操作桌面
Scripts/verify.sh

# 从 LaunchServices 检查正式应用自身能否读写窗口和建立监听
result="$(mktemp)"
open -n -g -W --stdout "$result" "$PWD/out/release/WindowIsle.app" --args --check-access
cat "$result"
unlink "$result"

# 桌面套件会投递事件。先退出已安装的窗屿，保证桌面解锁且无人操作
Scripts/verify.sh --live

# 单独重跑一类
Scripts/check-live.sh --isolate --interface
Scripts/check-live.sh --isolate --multi
Scripts/check-live.sh --isolate --visuals --stress-resize
Scripts/check-live.sh --isolate --system-input --stress-chords
WINDOWISLE_TEST_MODE=lab Scripts/check-live.sh --isolate --system-input --benchmark --queued-release

# 以下两项在正式版已运行时单独执行。第一项也会操作桌面
Scripts/verify-installed.sh --live
Scripts/measure-idle.sh 60
```

`--isolate` 只在验收时临时暂停冲突的原工具。窗口测试先核实两个测试包的身份，仅接受本次新启动的客户端。启用 `--system-input` 会操作当前桌面的光标和组合键，不应在办公中或其他 GUI 测试同时运行时使用。测试客户端在宿主意外退出后自动关闭。独立的 `--preview-fixtures` 仅在需要测试系统缩略图时使用。

安装包独立测试需要一块至少 1321 × 851 点的屏幕和默认的拖动、吸附、间距、分隔条及切窗设置。测试进程不导入产品代码，通过系统事件、辅助功能和窗口服务验证结果。它只在确认测试窗口和指针位置后按下鼠标。运行时可能产生临时的窗口撤销记录，重启窗屿后清空。资源读取使用两次单调计数的差值。CPU 以单个核心为 100%，使用 Mach 时基换算。把处理器包空闲唤醒和中断唤醒分开看，不能直接把 top 的累计 IDLEW 读成频率。

## 重建离线指南

使用系统临时目录接收应用的示例画面，无需授予窗屿「文稿」访问权限。操作视频只渲染程序内的原生视图和示例窗口。需要本地 ffmpeg、ffprobe 与 Python 3。若已有系统屏幕录制权限，可在 `--gallery` 参数后加 `--capture-own-windows`，只截取生成示例的进程自己的窗口。更新版本后应同步核实指南模板的测试数字。

```sh
Scripts/showcase.sh "$PWD/out/WindowIsle-demo.mp4"
gallery="$(mktemp -d)"
open -n -W "$PWD/out/debug/WindowIsle.app" --args --gallery "$gallery"
python3 Scripts/Guide/export.py "$gallery" "$PWD/out/WindowIsle-demo.mp4" "$PWD/out/Guide.html"
```

只在运行中临时保留直接访问窗口的对象。定位故障时优先使用「关于窗屿 → 复制诊断」。避免记录用户键入内容、窗口标题或屏幕截图。

## 原型来源和阅读记录

三个原项目都以创建本项目时实际工作区为准。MissionTab 使用当时含本地改动的工作区，保留原生概览、暖光与按键行为。Cursor Resize 以当前 AX 版本的固定锚点和反向收缩逻辑为基线。EdgeIsland 以 0.5.1 的四组分屏、补位、间距和多窗分隔条为基线。

- [Apple 窗口平铺](https://support.apple.com/guide/mac-help/tile-app-windows-mchlef287e5d/27/mac/27)、[Rectangle Pro 吸附区域](https://rectangleapp.com/pro/docs/snap-areas/) 和 [Wins 更新记录](https://wins.cool/changelog) 用于比较边缘命中、普通拖动与工具冲突。
- [Apple 设置页指南](https://developer.apple.com/design/human-interface-guidelines/settings) 和 [菜单栏指南](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar) 用于区分即时操作和持久设置。[SwiftUI Expert 技能](https://github.com/AvdLee/SwiftUI-Agent-Skill/blob/main/skills/swiftui-expert-skill/SKILL.md) 用于复核状态与渲染范围。
- [WWDC23 动效与弹簧](https://developer.apple.com/videos/play/wwdc2023/10158/) 和[用户提供的动效参考](https://x.com/maxinspo/status/2133112662493904933)启发了中途改向、弧线水滴和点阵落光。实际实现为原生绘制，不包含原视频素材。
- [辅助功能消息超时](https://developer.apple.com/documentation/applicationservices/1459345-axuielementsetmessagingtimeout) 用于限制慢响应客户端的影响。[Apple TN3127 签名要求](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements) 用于核实这次本地升级的身份连续性。
- [Hammerspoon 的 WindowManager 兼容性讨论](https://github.com/Hammerspoon/hammerspoon/issues/3897) 与 [Spaces 实现](https://github.com/Hammerspoon/hammerspoon/blob/master/extensions/spaces/spaces.lua) 用于交叉检查系统调度中心入口和兼容性。
