<a name="pull"></a>

# Pull · 拖一扇窗，摆好两扇

<img align="right" src="Resources/AppIcon.png" width="72" height="72" alt="Pull 应用图标">

Pull 是一款原生 macOS 窗口管理工具。左边写游记，右边挑照片，拖动文稿就能顺手把相册摆到旁边。

**[下载 Pull](https://github.com/zuozh11/pull/releases/latest)** · Apple 芯片 Mac · macOS 13 及以上 · [未经 Apple 公证，首次安装请看这里](Documentation/UserGuide.md#下载安装)

<a name="先试一次"></a>

按住 **Control**，从文稿窗口中央拖到屏幕左侧边缘的中段。**先别松手，按 Tab** 选中同一屏上的相册，再松开鼠标。

![按住 Control 从文稿中央拖到左边缘，按 Tab 预览右侧的相册，松开鼠标让两窗并排](Documentation/Media/pair-windows.gif)

再按一次 **Tab** 换一扇。只想摆好当前窗口，拖到边缘直接松手就行。

## 不用拖到屏幕边上，也能并排

拖着文稿的标题栏左右轻摇，指针旁就会出现「随手岛」。滑到左半格松手。只剩一个空位和一扇候选窗时，Pull 会自动把相册放到右边。

![拖住文稿标题栏左右轻摇，在随手岛选左半格松手，唯一剩下的相册窗口自动补到右半屏](Documentation/Media/shake-layout.gif)

## 给文稿多留一点位置

把指针移到两扇窗的接缝中段。白条出现后，按住它往右拖，文稿变宽，相册跟着收窄。

![指针移到接缝中段，按住白条左右拖动，两扇窗口的外边缘保持不动](Documentation/Media/resize-together.gif)

## 找回被挡住的相册

轻按 **⌘Tab** 快速切换。想看清再选，就长按 **⌘Tab** 打开调度中心。看到相册被选中，松开 **⌘** 就回到相册。

![长按 ⌘Tab 进入调度中心，相册高亮时松开 ⌘，相册回到文稿前方](Documentation/Media/switch-windows.gif)

## 下次还这样摆

点菜单栏的 Pull，打开「布局收藏」。第一次点「选择窗口收藏…」，勾选文稿和相册，取名「工作」并保存。以后这两扇窗挪乱了，从菜单栏点一下「工作」，就能回到原来的位置。

![收藏文稿和相册的并排布局，窗口挪乱后从菜单栏选择「工作」，恢复左边文稿、右边相册](Documentation/Media/restore-layout.gif)

<a name="首次设置"></a>
<a name="安装与升级"></a>
<a name="权限和兼容性"></a>

## 开始使用

Pull 在菜单栏运行，支持简体中文和英文。安装包使用本地签名，未经 Apple 公证，首次打开时系统可能拦截。请先看[安装与升级](Documentation/UserGuide.md#安装与升级)。

按向导开启「辅助功能」即可拖窗。窗口缩略图需要 macOS 14 及以上和录屏权限，也可以只用图标和文字选窗。

<a name="手势与分屏"></a>
<a name="原生调度中心"></a>
<a name="布局收藏"></a>

[使用指南](Documentation/UserGuide.md) · [手势与分屏](Documentation/UserGuide.md#手势与分屏) · [原生调度中心](Documentation/UserGuide.md#原生调度中心) · [布局收藏](Documentation/UserGuide.md#布局收藏)

<a name="参与开发"></a>
<a name="维护"></a>

[报告问题](https://github.com/zuozh11/pull/issues/new?template=bug_report.yml) · [提出建议](https://github.com/zuozh11/pull/issues/new?template=feature_request.yml) · [参与开发](CONTRIBUTING.md) · [维护笔记](Documentation/Engineering.md)

Pull 使用 [MIT 许可证](LICENSE)。[MissionTab](Resources/MissionTab-LICENSE.txt) 和 [Cursor Resize](Resources/CursorResize-LICENSE.txt) 保留各自的许可声明。
