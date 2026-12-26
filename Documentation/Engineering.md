# Pon! 维护笔记

## 模块分工

| 目录 | 主要职责 | 易回归的边界 |
| --- | --- | --- |
| `App` | 生命周期、接管旧工具、偏好、菜单栏、登录项、软件更新 | 启动失败时保留设置入口，监听失效时交还旧工具 |
| `Input` | 键盘、修饰键拖动、原生点击回放、串行窗口更新 | 不截取普通鼠标移动，按键和松手顺序不能颠倒 |
| `PonLayout` | 独立 SwiftPM 目标，计算分屏、接缝、坐标与尺寸 | 只依赖 Foundation 和 CoreGraphics，不能访问应用窗口、偏好或输入队列 |
| `Tiling` | 吸附、岛、配对、联动、换位、撤销 | 真正落位前再次核对窗口，同一次操作合并为一组 |
| `Mission` | 同屏焦点历史、原生调度中心、选择与关闭 | 只在对象唯一且仍被指向时执行，保持系统原生行为 |
| `Settings` | 设置与交互预览、快捷键录制、权限引导 | 关闭窗口后停止演示并解除临时监听 |
| `Shared` | 屏幕坐标、窗口编号、AX 操作和系统可选接口 | AX 和 WindowServer 可能在不同帧报告变化 |
| `Lab` | 实机回放、画面检查、权限向导验收 | 仅 Debug / Lab 编译，正式应用不包含 |

侧栏有八个入口，默认打开第一项「通用」。第二项「概览」展示自由拖放、智能平铺、调度中心 Plus，偏好设置包括快捷键、应用例外、关于 Pon!。整段演示播放完后开放交互，功能页可点播具体动作。默认值和依赖见[设置清单](SettingsInventory.md)。

用 Scripts/build.sh 构建时，链接 SDK 取自当前 Xcode，最低系统版本取自 Info.plist。用 `xcrun vtool -show-build out/release/Pull.app/Contents/MacOS/Pull` 核对 sdk 与 minos，避免 Swift Build 把两者都写成旧系统版本，导致标准控件沿用旧外观。

macOS 26 起，设置页开关和滑杆沿用系统交互，操作按钮、侧栏与演示控制条用 [Design.swift](../Sources/Pon/Settings/Design.swift) 的原生玻璃，选窗面板、快捷键提示与操作反馈用 [PanelMaterial.swift](../Sources/Pon/Shared/PanelMaterial.swift)。旧系统回退到系统材质。缩略图卡片保留在面板根视图下，方便按窗口编号更新。灵动岛沿屏幕顶边展开，黑色外壳与布局格共享缩放坐标。内屏通过刘海左右可用区域与安全高度确定收起尺寸，外接无刘海屏沿用顶边入口。分屏预览用低不透明度的系统玻璃，玻璃、轮廓和[落点小地图](../Sources/Pon/Tiling/LandingMap.swift)共用一组弹簧采样。小地图按屏幕或联动区域内的实际目标矩形绘制，避开顶部托盘，空间不足时隐藏。

复看玻璃时直接使用签名的 Debug 应用，传入 `--gallery <目录> --capture-own-windows --compact`。确认已有录屏权限，只检查自建窗口。离屏缓存无法完整呈现系统合成的玻璃。

## 从改动找到入口

| 想改什么 | 先看哪里 | 需要保持的行为 |
|---|---|---|
| 分屏比例、接缝、最小尺寸 | [PonLayout](../Sources/PonLayout) 的 [Tile](../Sources/PonLayout/Tile.swift)、[SplitSeam](../Sources/PonLayout/SplitSeam.swift)、[WindowDestination](../Sources/PonLayout/WindowDestination.swift) | 同一组屏幕坐标的计算可离线重放，实窗读写留在应用层 |
| 拖动与松手 | [WindowDrag](../Sources/Pon/Tiling/WindowDrag.swift)、[SwapOffers](../Sources/Pon/Tiling/SwapOffers.swift)、[TilingEngine](../Sources/Pon/Tiling/TilingEngine.swift) | 换屏时清空原来的停留状态，松手后固定目标，后到的事件不重选窗口 |
| 窗口转场、松手跳变、补位迟滞 | [SystemWindow](../Sources/Pon/Shared/SystemWindow.swift)、[SnapMotion](../Sources/Pon/Tiling/SnapMotion.swift)、[SnapWriter](../Sources/Pon/Tiling/SnapWriter.swift)、[Companion](../Sources/Pon/Tiling/Companion.swift) | 区分应用接受写入、画面开始移动和最终落位。改动时序前先看[原生转场实验与复测方法](Verification.md#pon-原生窗口转场与补位) |
| 白色平铺把手 | [Divider](../Sources/Pon/Tiling/Divider.swift)、[DividerAppearance](../Sources/Pon/Tiling/DividerAppearance.swift)、[DividerHints](../Sources/Pon/Tiling/DividerHints.swift) | 只有交互把手接鼠标。动画结束不能覆盖新按下的操作 |
| 窗口执行、菜单、撤回 | [Placement](../Sources/Pon/Tiling/Placement.swift)、[GroupPlacement](../Sources/Pon/Tiling/GroupPlacement.swift)、[LayoutCommands](../Sources/Pon/Tiling/LayoutCommands.swift)、[LayoutUndo](../Sources/Pon/Tiling/LayoutUndo.swift) | 按实际落位记账，换位复核两端，成功后置前拖动的窗口，撤销逐窗处理 |
| 调度中心选窗 | [MissionSession](../Sources/Pon/Mission/MissionSession.swift)、[MissionController](../Sources/Pon/Mission/MissionController.swift) | 会话决定选谁，控制器独立处理事件投递和焦点转移 |

## 关键取舍

- 菜单栏左右键共用 `NSStatusItem.menu`。打开时按进程和窗口编号绑定目标，延迟执行前核实操作编号。更新可用时置顶显示更新入口。手动退出走 `confirmPonQuit()`，不改变系统注销、安装升级和服务交还流程。
- 从其他应用首次打开设置时，先请求激活，再创建 SwiftUI 窗口。激活尚未完成时也要将设置置前。复测时用自建普通窗口遮住设置保存的位置，首次选择「设置」后检查窗口层序、可见性和键盘焦点。

- 「调度中心 Plus」的 `commandTab` 控制按窗切换和原生调度中心增强。`smartQuickSwitch` 默认优先找被挡住的同屏窗口。轻按快切，按住 ⌘ 达 180 毫秒进入调度中心。自动聚焦默认关闭，九宫格默认开启，已有偏好保持不变。窗口景深由 `depthStrength` 控制，默认 1。设为 0 时跳过壁纸合成，保留独立的图标和蓝色遮罩。
- [MissionPairing](../Sources/Pon/Mission/MissionPairing.swift) 只跟踪原生概览内开始的左键拖动。拖动源的 AX 按钮可能留在原处，用 WindowServer 实时位置确认跟手，按其他 AX 按钮的最新边界命中。松手后先复核窗口和显示器，退出概览并等桌面位置恢复，再将拖动窗作为 `Placement.pair` 的 selected。拼接和撤销共用 `LayoutHistory`，搭档只用于概览提示，手动接缝和多窗仍按几何判断。
- 调度中心每帧更新窗口和指针命中。窗口顺序、缩略图位置、实际窗口位置、选择、悬停、入口、外观和景深都没变化时复用标记布局。壁纸和权重异步到达会让下一帧重排。关闭或退出前另行核实。仅调整主题时保留当前输入监听。
- 系统坐标统一以主屏左上角为原点，按显示器 ID 区分屏幕。分屏使用可用区域，边缘命中使用整屏。进入调度中心前保存可用区域，避免 Dock 暂时隐藏改变分割线。
- 普通拖动在系统收到事件后旁观。按下时记住窗口身份、位置和层级。能直接识别窗口编号时，到第一次拖动才在后台读取辅助功能信息。遇到同框辅助层或系统不提供编号时仍从按下开始识别。确认窗口真的移动后才计算换位候选，选中文字不会触发换位。新按下、切换屏幕、暂停和授权变化会取消过时查询。
- 自由拖放根据 `dragModifiers` 匹配完整组合，默认 Control。按住组合并按下鼠标左键时，立即将命中的窗口置前。未超过拖动阈值就松手时，将原始点击回送给原应用。中央移动在串行队列合并更新。标准窗口能移动但不能调整尺寸时，全窗都按移动处理。应用拒绝固定对边时，保留已接受的大小，反向拖动时再尝试定位。独立缩放先核对可见窗边的进程和窗口编号，在原鼠标事件中把按下、拖动和松开的位置映射到窗边（内移 2 点）或角（内移 5 点）。手势开始前无法核实时沿用辅助功能缩放。原生按下送出后不再切换缩放方式。Esc 与鼠标松手共用事件端口，避免不同队列在同一帧中逆序到达。普通快捷键仍由独立键盘监听处理。
- 等待分隔条时，第一次移动安排 75 毫秒后检查最新位置。指针进入正在播放落位提示的接缝时，提前执行同一次检查。提示不参与点击，窗口或遮挡变化后仍按当下的可见段判断。调度中心刚开始切换时立即恢复逐次响应。如果无法使用该接口，保留 AppKit 的全局观察。
- 指针从窗口内靠近接缝中段时，分隔条在距边缘 20 点内提前出现。白条宽 7 点，热区沿白条的实时长度覆盖整道缝，并向两侧窗口各延伸 3 点，窄缝或无缝时保留白条宽度。显示后定期复核接缝。双窗白条中心在可见接缝的 38%～62% 跟随指针，两端各有 8% 停留区。指针还没碰到白条时只显示预览。三窗错位时按实际开口裁剪热区，避开被遮挡的部分。淡入期间可能先观察到鼠标已按下，再收到 AppKit 派发的按下事件。此时穿透开关只影响下一次命中，已派发的事件仍按原坐标和当时的把手热区判断。超出 30%～70% 立即撤掉点击区域。三窗主把手使用相同的激活范围，固定居中。悬停和移动缩放提示共用可反向的淡入淡出，关闭动效时立即显隐。按住已显示的白条时只核对原分屏窗口，不因接缝其他位置的遮挡变化取消。热区以外的靠近提示区不拦截点击。拖动仅更新预览，松手时允许窗口服务与辅助功能的读数相差 1 点，按实测起点计算位移与撤销。按下后锁定沿接缝的抓取位置，只用垂直接缝的位移调整窗口比例。拖动和松开使用事件自身的坐标，防止后续鼠标移动改变松手位置。
- 对开启增强辅助功能的窗口，在每次更新与 Esc 还原期间临时关闭系统的异步几何动画，随即恢复原状态。取消后的下一次反向缩放必须保持原对角锚定。
- 窗口操作以进程号和窗口编号匹配，不用标题或相似位置替代。单窗吸附可直接使用已确认的 AX 元素。F3 或手势进入调度中心时，回车锁定指针命中的缩略图，下一帧复核窗口和显示器。最小化、关闭和退出前，指针、窗口、进程和调度中心状态必须再次匹配。
- 空格按下即清理悬停、排队请求和标记，交由系统预览。AX 按钮可能仍在原位，需核对同屏 WindowServer 实际尺寸，缩略图稳定后再恢复。复测时放大一扇窗，把指针移到它覆盖的另一扇窗上，验证回车、方向键、M、⌘W、⌘Q 均不操作下层窗口，再用空格、Esc 和原生退出分别检查恢复。只用自建窗口。
- 方向键优先选择同排或同列窗口。用上方两窗、下方一扇宽窗复测，空间栏收起和展开时，两侧按 ↓ 都应到宽窗。候选近似对称时，立即按 ↑ 应原路返回。Tab、鼠标接手或布局变化后不沿用上次方向。普通选窗的外框由系统绘制。检查关闭圆盘下方没有矩形缺口，标签仍避让圆盘，底色仍裁掉其他窗口。
- 普通选窗和拼接共用浅蓝底。macOS 26 起用 18% 不透明度的原生玻璃打底，上方独立绘制从左上到右下的浅蓝渐变，两者共用圆角和遮挡裁剪，不再叠加纯色底。短边不足 56 点、开启「降低透明度」或旧系统用纯色浅蓝底，拼接时叠加纯色半透明黄。切换大小不同的缩略图检查圆角和遮挡，拼接换边只移动黄色层的半窗裁剪区。
- 拼接时整窗外框距窗边留出 1.5 点透明间隔，向外绘制 4.75 点宽的单条蓝边。整窗复用普通选中的同一张玻璃和完整浅蓝渐变，暖黄渐变与浅蓝渐变使用相同的整窗坐标、方向和色标位置，只露出指针所在半边。两色共用圆角和遮挡裁剪，外框单独裁剪。跨中线复测黄色即时换边，右半窗左上角和左半窗右下角都不应出现新的反光。另一半始终保持浅蓝，取消后悬停已有搭档，确认只剩弱提示。
- F3 或手势进入后用方向键走到同屏边界，验证 Control 加方向键仍交给系统。按 M 后检查只最小化指定窗口、重排结束补选相邻窗。重排时移动鼠标或取消，验证不会抢回。长按 ⌘Tab 时按住 ⌘ 重测方向键和 M。
- 一次拖动、连续补位或接缝调整有独立编号。后续手势会使异步校正失效。不同空格可以连续选择，正在落位的候选不能重复选择。多窗摆放先检查全组，按实际落位记录历史。换位与并排时遇到窗口消失、外部移动或无法确认写入，逆序核对身份和实际位置，只恢复仍与记录完全一致的窗口。
- `WindowDestination` 用目标区域和窗口实际接受的尺寸决定位置。靠右、靠下的格子保留相应外边，居中按实际尺寸计算。可移动的标准窗口即使不支持缩放也能参与，固定的同框辅助层仍须核对归属。应用拒绝目标尺寸时不报错、不撤回。接受落点时允许小于 3 点的取整差值，记录实测结果。并排和两窗补位优先压缩能让出空间的一侧，确实放不下则允许重叠。窗口预览继续展示目标布局，松手后才协商实际尺寸。
- 已知目标按编号一起检查，判断层级、遮挡和辅助窗口归属仍要读取完整顺序。原生转场期间，WindowServer 可能落后 AX 约 500 毫秒。后续布局命令、撤销和把手反馈等到触发后 540 毫秒再核对，期间不按中间画面清理配对。普通换位后若只有应用确认位置，撤销等一帧再核对整组。新操作或 Esc 会取消这次复核。菜单和小岛按窗口独立撤销，关闭或另行移动的跳过，仍在原位但暂时无法核实的保留供重试。原屏幕断开时，按记录的工作区在当前屏幕重算位置。
- [SnapMotion](../Sources/Pon/Tiling/SnapMotion.swift) 在贴边、岛内落位、补位、居中、铺满、临时独享与返回、还原、跨屏、上一窗口并排、换位和撤销时预先准备 AX 参数。分隔条只在松手后首次试缩时触发，按实测最小尺寸继续调整。每次布局由 [SystemWindow](../Sources/Pon/Shared/SystemWindow.swift) 连发两次 `com.apple.expose.front.awake` 并立即写入。同应用顺序提交，不同应用并行。只移动时只写位置，不逐帧写外窗。
- [SnapWriter](../Sources/Pon/Tiling/SnapWriter.swift) 处理有编号的外部窗口拖放。以松手时窗口与各屏相交面积最大者判定归属，部分出屏也可同屏。目标在同屏工作区内、位置和尺寸都变化且已发出转场通知时，先写位置，再每隔约 2 毫秒异步查看该进程和窗口编号的 WindowServer 展示坐标。起动或等满 46 毫秒后，复核身份及 AX 矩形再写尺寸。等待期间让出 AX 队列，取消、再抓取或发现外移时停止旧写入。复测时把窗口拖到部分出屏再选岛内格子，松手后立即抓回，检查旧尺寸不会追写。
- 拖放时若外窗暂时不响应，或写入后仍停在松手位置，等待 50 毫秒再尝试一次。只在原进程、窗口编号、AX 和 WindowServer 的松手矩形都核对通过且鼠标已松开时继续，不重复触发系统转场。测试时让自建窗口在落位前暂停响应 115 毫秒，恢复后应完成分屏。期间取消则保持原位。
- 设置窗口由 Pon! 自己管理，单窗落位沿用预览弹簧在主线程更新，先按最小尺寸算出贴边位置。新手势、窗口关闭或外部移动会中断。复测左右贴边和铺满，关闭动效时应立即落位。
- 其他路径仅在发出转场通知、起终矩形都在目标工作区内且位置和尺寸各写一次时，先移动再改尺寸。跨进程并行时，后台窗口从开始写位置到写尺寸预留 8 毫秒，首次 AX 调用已耗费的时间计入其中。前台、单进程或无法识别前台进程时不等待。跨屏、三步校正、单属性写入和未触发转场时沿用原顺序。复测时交换两个应用的前后台，分别并排并立即撤销，核对动画和最终位置。
- 这是未公开的 App Exposé 行为，两次通知不保证原子性，可能短暂出现系统图层或多窗不同步。不要重试通知或模拟 Esc。关闭界面动效、开启减少动态效果、按住鼠标、概览已打开、调度中心退出配对、缺少系统入口或上次转场仍在进行时不另触发。手动复测使用自建双窗，换位后立即撤销，核对两窗复原、焦点和无关窗口，再关动效对照。
- 同一批排队命令执行最后一次选择，Esc 或新手势使旧回调失效。点击或回车选择补位时，在原有三次查询内跟随同一窗口编号。确认落位后，仅最新的手动选择能激活并抬起原窗，无法核实原前台窗口或用户已切窗时跳过激活。自动补位仍先激活。选窗补位只剩一格一窗时先直接放置，需要手选或自动放置失败才创建卡片。
- 原生拖窗确认移动后或自由拖放中央移动时，在当前显示器顶部中央弹出小岛，靠近展开，离开折叠，松手消失。入口使用屏幕完整坐标，布局格与右端撤回位于菜单栏及摄像头安全区下方，跨屏重新判定。岛内不计时，撤回移入即高亮，松手执行。贴边和交换按同一目标的事件时间计算 220 毫秒。计时器只刷新预览，切换或中断清零。布局格移入即预览，松手落位，离开后可重新选择。撤回在按下时至少匹配一扇窗，松手后逐个核对身份。交换提示默认位于拖动窗口下方。指针距胶囊边缘 180 点以内时，按距离平滑透显与拖动窗口重叠的部分，60 点内完全显示。移出时沿同一曲线回退，未遮挡部分保持可见。源窗遮挡不影响候选资格，其他遮挡仍按按下时判断。仅进入胶囊才触发预览和计时。在已激活的胶囊内松手后，只复核选定窗口和屏幕，不再检查胶囊上方的遮挡。入口和选格区内暂停贴边及交换，顶部其他区域保留贴边铺满。灵动岛分屏固定展示五组共 12 格，最左侧为铺满单格，无补位。
- 黄色落点沿连续曲线移动，快速反向从当前速度接续。真实命中框独立于光效。灵动岛外壳只负责显示，布局格和撤回的判定仍按原坐标计算。九宫格、分隔条、灵动岛分屏的格子和水滴使用可复用的 Core Animation 图层，避免反复分配大尺寸位图。动画结束后停止定时器，系统「减少动态效果」优先于应用偏好。
- 同一应用有多个候选时，后台按进程读取一轮可见窗口的标题，只显示与本次候选编号匹配的不同标题。取图失败仍可按图标和文字选择。面板结束时取消查询，窗口标题和预览都不落盘。
- 旧工具接管只处理已知的本机安装路径和服务标签。同次开机保存被暂停项目清单，异常终止后可恢复。正常退出先停监听并清空写入，再交还旧工具。不写 Hammerspoon 配置、LaunchAgent、系统隐私数据库或其他窗口管理器的选项。

## 多语言与兼容升级

SwiftPM 包、产品、目标与源码目录统一使用 `Pon`，显示名称始终是 Pon!。仅在打包时把可执行文件放到 `Pull.app/Contents/MacOS/Pull`，保留签名、权限、登录项和更新兼容性。保留旧版偏好键、颜色原始值、单实例锁和跨进程通知。常规应用包从 `Bundle.main` 加载语言，SwiftPM 开发构建从 `Bundle.module` 读取同一套资源。开发语言为英语。语义键的第一段是对应的表名，包括 `app`、`gestures` 与 `settings`。新增文案需要同步编辑全部支持的 .lproj 目录。命令、窗口和设置页用稳定 ID 关联。旧偏好的中文枚举值仅用于兼容存储。

- 选择国际化语言时遵循 macOS 应用语言优先级。开发时用 `-AppleLanguages '(en)'` 或 `-AppleLanguages '(zh-Hans)'` 作为进程参数，无需修改系统偏好。
- 首次迁移读取旧域中的 Pull 偏好，再考虑 1.0 旧键。已有的 Pull 数据优先，旧版 `Pull.layouts.v1` 原样保留，运行时不再解析或应用。不迁移旧工具的运行清单、接管、登录或欢迎页状态。
- `swift Scripts/DrawIcon.swift` 将 Faces.svg 以两倍分辨率渲染后缩至 1024 像素，生成图标前景，并从 AppIcon.png 生成旧工具链使用的 ICNS。Xcode 26 及以上打包时编译 AppIcon.icon。设置、关于与引导共用透明底 BrandMark.png（源文件 BrandMark.svg），状态栏使用单色 MenuBar.svg。Pon! 黄用于选中底色与预览，正文和图符使用高对比色。

## 仓库维护

日常改动遵循[贡献指南](../CONTRIBUTING.md)。PR 的 `Swift tests` 保留原检查名，在 macOS 26 托管机上先执行 `Scripts/format.sh --check`，再构建应用并检查独立验收程序能否编译。`Scripts/format.sh` 会按根目录的 `.swift-format` 自动整理 Swift 包、源码和脚本，使用 4 个空格、每行 116 列，保留有意义的手动换行。按改动做针对性验证，不维护常驻单元测试套件。不要给外部 PR 提供签名凭据、桌面权限或自托管的个人 Mac。正式打包在确认过的提交上单独进行。

合并自己提交的 PR 时，先确认仓库的 `git config --local user.email` 是本人 GitHub 隐私邮箱。GitHub 合并时可能使用账户邮箱，可用 `gh pr merge <编号> --squash --author-email "$(git config --local user.email)" --match-head-commit <已验证的提交哈希>` 指定邮箱和已检查的版本。合并外部 PR 时保留贡献者身份。

根目录的 [LICENSE](../LICENSE) 随应用一起打包。发布时从验证过的 `main` 提交创建 `vX.Y.Z` 标签，再用该标签创建 GitHub Release。支持更新的正式包默认联网检查，全新安装默认自动下载安装，升级沿用已有选择。应用本地签名与更新的 Ed25519 验签分开。首次安装和不带更新器的旧版需手动安装，打包、验签和上传要求见[更新发布](Updates.md)。

主分支保护模板在 [main.json](../.github/rulesets/main.json)。文件本身不会启用保护。仓库支持规则集后，确认 PR 中的 `Swift tests` 已通过，再到 Settings → Rules → Rulesets 导入 JSON。确认仅匹配 `main`、状态为 Active、审批人数为 0，并要求通过该检查。修改 CI 任务名称时同步更新线上规则和模板。

## 本机签名

普通构建会检查已安装的 Pon!。若安装版沿用原本地证书，保留该标识和签名。新环境的默认标识为 `local.zuozhi.Pull`，证书名为 `Zuozhi Local Signing`。可用 `PULL_SIGN_IDENTITY`、`PULL_BUNDLE_ID` 和 `PULL_OUTPUT_ROOT` 分别指定身份、应用标识和输出根目录。指定身份时同时显式给出对应标识。

`Scripts/create-signing-identity.sh` 仅在新的本地开发机上按需创建一次证书，不修改信任设置。密钥保留在登录钥匙串中。首次使用新密钥可能需要本人在系统钥匙串弹窗中确认。切勿记录密码或将密钥纳入 Git。

明确准备切换且本人在 Mac 旁时运行 `Scripts/install.sh --switch-signing`。脚本核验旧签名，先构建并通过 LaunchServices 预检新身份。在新应用取得辅助功能与输入监听之前不会停止现有版本。新身份缺权限时会从 signature-preflight 目录启动独立向导。它只检查权限，不接管窗口。取消或未明确继续时保留原版。系统要求重启时，可以授权后重新执行切换命令。缩略图依赖额外的屏幕录制权限，可不授权。安装期间仅在同一暂存目录保留旧版，验证失败则还原，成功即清理。切换签名还会在安装后再检查一次权限。切换成功后用正式安装版的 `--setup` 接续缩略图授权，引导结束后打开「通用」。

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

[首页](../README.md)沿用 [Scripts/Media/export.sh](../Scripts/Media/export.sh) 导出的示例动图，文件位于 `Documentation/Media`。导出脚本复用设置页的 `WindowDemo`，可单独指定 `resize-together` 或 `switch-windows`。本地检查时设置 `MEDIA_OUTPUT` 为临时目录，避免覆盖首页文件。

[历史验证记录](Verification.md)只对应所列版本。旧版离线指南生成工具随 1.4.3 源码归档。

只在运行中临时保留直接访问窗口的对象。定位故障时优先使用「关于 Pon! → 复制诊断」。避免记录用户键入内容、窗口标题或屏幕截图。

## 原型来源和阅读记录

三个原项目都以创建本项目时实际工作区为准。MissionTab 使用当时含本地改动的工作区，保留原生概览、暖光与按键行为。Cursor Resize 以当前 AX 版本的固定锚点和反向收缩逻辑为基线。EdgeIsland 以 0.5.1 的四组分屏、补位、间距和多窗分隔条为基线。

- [Apple 窗口平铺](https://support.apple.com/guide/mac-help/tile-app-windows-mchlef287e5d/27/mac/27)、[Rectangle Pro 吸附区域](https://rectangleapp.com/pro/docs/snap-areas/) 和 [Wins 更新记录](https://wins.cool/changelog) 用于比较边缘命中、普通拖动与工具冲突。
- [Apple 设置页指南](https://developer.apple.com/design/human-interface-guidelines/settings) 和 [菜单栏指南](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar) 用于区分即时操作和持久设置。[SwiftUI Expert 技能](https://github.com/AvdLee/SwiftUI-Agent-Skill/blob/main/skills/swiftui-expert-skill/SKILL.md) 用于复核状态与渲染范围。
- [WWDC23 动效与弹簧](https://developer.apple.com/videos/play/wwdc2023/10158/) 和[用户提供的动效参考](https://x.com/maxinspo/status/2133112662493904933)启发了中途改向、弧线水滴和点阵落光。实际实现为原生绘制，不包含原视频素材。
- [辅助功能消息超时](https://developer.apple.com/documentation/applicationservices/1459345-axuielementsetmessagingtimeout) 用于限制慢响应客户端的影响。[Apple TN3127 签名要求](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements) 用于核实这次本地升级的身份连续性。
- [Hammerspoon 的 WindowManager 兼容性讨论](https://github.com/Hammerspoon/hammerspoon/issues/3897) 与 [Spaces 实现](https://github.com/Hammerspoon/hammerspoon/blob/master/extensions/spaces/spaces.lua) 用于交叉检查系统调度中心入口和兼容性。
