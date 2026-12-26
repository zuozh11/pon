<a name="pull"></a>

<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Documentation/Media/PonDark.svg">
    <img src="Documentation/Media/Pon.svg" width="236" alt="Pon!">
  </picture>
</h1>

**自由拖放、智能平铺、调度中心 Plus**

Pon! 是一款原生 macOS 窗口管理工具。左边写游记，右边挑照片。想给文稿多留一点位置？把两扇窗口之间的白条往右一拖。

**[下载 Pon!](https://github.com/zuozh11/pon/releases/latest)** · Apple 芯片 Mac · macOS 13 及以上 · [未经 Apple 公证，首次安装请看这里](Documentation/UserGuide.md#下载安装)

Pull 从 1.4.0 起更名为 Pon!。使用 Pull 1.3.0 的用户可在「关于 Pull」中检查更新，无需卸载。

<a name="先试一次"></a>

![拖动平铺把手，文稿变宽、相册跟着收窄](Documentation/Media/resize-together.gif)

## 自由拖放

按住 **Control** 从中央拖动文稿，免去寻找标题栏的麻烦。从四边或四角起拖就能调整大小。想换个按键，可以在「自由拖放」里选一个或组合多个修饰键。

## 智能平铺

拖到屏幕两侧或角落，稍停看见预览后松手。也可以把窗口拖到屏幕顶部中央，在「灵动岛分屏」的左右均分布局中滑入左半格松手。只剩一个空位和一扇候选窗时，默认会把相册放到右边。

开始拖窗时，屏幕顶部中央会弹出一座小黑岛。靠近展开，移开收拢，松手消失。五组布局共 12 格，移入预览，松手落位。最左边的单格用于铺满，最右边可以撤回上次布局，都不用等。

两扇窗并排后，把鼠标移到它们之间，就能用开头的**平铺把手**调整比例。

## 调度中心 Plus

用 F3 或手势打开调度中心，把一扇窗拖到同屏另一扇窗的左半边或右半边。目标窗整扇泛蓝，亮黄的半边就是拖动窗的落位。松手即可并排。

轻按 **⌘Tab** 快速切换。想看清再选，就长按 **⌘Tab** 打开调度中心。看到相册被选中，松开 **⌘** 就回到相册。

![长按 ⌘Tab 进入调度中心，相册高亮时松开 ⌘，相册回到文稿前方](Documentation/Media/switch-windows.gif)

<a name="首次设置"></a>
<a name="安装与升级"></a>
<a name="权限和兼容性"></a>

## 开始使用

Pon! 在菜单栏运行，支持简体中文、繁体中文、英语、日语、韩语、西班牙语、法语、德语、葡萄牙语（巴西）、意大利语和俄语。安装包使用本地签名，未经 Apple 公证，首次打开时系统可能拦截。请先看[安装与升级](Documentation/UserGuide.md#安装与升级)。

从菜单栏打开「设置…」，在概览里点选任意场景播放。想单独看某个动作，点设置项旁的播放按钮。

按向导开启「辅助功能」即可拖窗。窗口缩略图需要 macOS 14 及以上和录屏权限，也可以只用图标和文字选窗。

<a name="手势与分屏"></a>
<a name="原生调度中心"></a>

[使用指南](Documentation/UserGuide.md) · [手势与分屏](Documentation/UserGuide.md#手势与分屏) · [原生调度中心](Documentation/UserGuide.md#原生调度中心)

<a name="参与开发"></a>
<a name="维护"></a>

[报告问题](https://github.com/zuozh11/pon/issues/new?template=bug_report.yml) · [提出建议](https://github.com/zuozh11/pon/issues/new?template=feature_request.yml) · [参与开发](CONTRIBUTING.md) · [维护笔记](Documentation/Engineering.md)

Pon! 使用 [MIT 许可证](LICENSE)。[MissionTab](Resources/MissionTab-LICENSE.txt) 和 [Cursor Resize](Resources/CursorResize-LICENSE.txt) 保留各自的许可声明。
