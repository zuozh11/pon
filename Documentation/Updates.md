# Pon! 更新发布

正式包使用 [Sparkle 2.11.0](https://sparkle-project.org/documentation/)，支持 Apple 芯片和 macOS 13 以上系统。首次安装需手动下载并移入“应用程序”。本地证书没有 Apple Developer ID 公证，系统可能拦截首次启动。Pull 1.3.0 可通过原更新地址升级到 Pon!。1.2.2 及更早版本需手动升级一次。

## 发布前

- 在装有 Xcode 和 Swift 6 的 Apple 芯片 Mac 上构建。钥匙串需有与已发布版本相同的代码签名身份及配套私钥，身份名称见 [发布脚本](../Scripts/prepare-update.sh) 的 `PULL_SIGN_IDENTITY`。SwiftPM 按 Package.resolved 获取框架及官方工具，首次构建需要联网。
- 将与应用公钥对应的独立 Ed25519 更新私钥保存在发布脚本中 `key` 指定的本机非同步位置，文件由当前用户持有，权限为 0600，不能用符号链接。发布前将其和代码签名身份分别做加密离线备份，限制访问并验证可恢复性。不要打印私钥、提交到仓库、传给 CI 或放入应用。丢失私钥会中断既有客户端的自动升级，不能直接换公钥。
- 获准发布后从已验证的 main 提交构建。先在 Resources/Info.plist 递增展示版本和整数构建号（如 1.4.0、140），核对构建号大于所有已发布版本。保留原应用包名 `Pull.app`、应用标识和公钥。

## 准备和验签

在仓库根目录运行

```sh
Scripts/prepare-update.sh
swift Scripts/verify-update.swift
```

第一条命令构建、签名、生成 ZIP 和更新清单，再验签并解压复核嵌套代码签名。第二条可单独离线运行，仅用源码中的公钥验证清单、版本、地址和 ZIP，可追加目录参数替代 out。两条命令均不会上传。

在 GitHub 为同一提交创建对应标签的草稿 Release（例如 v1.4.0），同时上传 `out/Pon-1.4.0-arm64.zip` 和 `out/appcast.xml`，不要编辑、重压缩或改名。核对后发布为最新正式版。清单固定访问 [latest/download/appcast.xml](https://github.com/zuozh11/pon/releases/latest/download/appcast.xml)，ZIP 指向对应标签。发布后将两个附件重新下载到空目录，用相同源码离线验签。另从 Pull 1.3.0 内置的旧地址 跟随重定向下载清单，确认与新地址的内容一致。

## 更新行为

全新安装默认自动检查并自动安装。保留用户已有的 Sparkle 偏好。用户开启自动安装后，Sparkle 会在后台下载、验签并准备更新。Pon! 正常退出时，Sparkle 尝试完成安装，下次打开即可使用新版本。Pon! 不会主动强制重启。权限不足时可能需要用户确认。

运行中发现需要确认的更新时，由 Sparkle 显示标准更新窗口。窗口是否置前由 Sparkle 控制。关于页和侧栏的提示仍保留，点“检查更新”可以把已有窗口带到前台。自动安装已准备就绪时，普通更新可以在后台完成，关键更新仍可能弹窗。

清单必须签名且应用标识匹配，验签失败不会因超时而放宽。ZIP 在解压前验签。

## 隔离复测

`Scripts/build.sh` 仅为正式应用标识的 release 包接入 Sparkle，`PullUpdates.start()` 也会检查标识。普通 SwiftPM 构建、调试包和验收包均不启用更新。直接修改 Pull 的标识无法复测。原测试在 out 下临时创建独立的无界面 Probe.app，未修改 Pull 或安装版，测试程序不随仓库分发。

### 检查与手动继续

1. 用 Clang 将临时 Objective-C 程序链接到 SwiftPM 产出的 Sparkle.framework，设置对应的运行时搜索路径。复制 Resources/Info.plist 到测试包，替换应用名和可执行文件名，使用带随机 UUID 的独立标识和偏好域，构建号设为 129。
2. 临时生成 Ed25519 密钥对，只把公钥填入测试包的 `SUPublicEDKey`。复制构建号 130 的 appcast.xml，移除末尾签名注释，保留完整 XML。将清单应用标识改成测试标识，ZIP 地址指向不提供下载的回环地址。用 Sparkle 的 `sign_update --ed-key-file` 指定临时密钥文件重新签署清单。仅在 127.0.0.1 随机端口提供该清单，将测试包的 `SUFeedURL` 指向它。保留所有验签要求。
3. 以测试包作为宿主和应用，直接创建 `SPUUpdater`，使用无界面的用户驱动替身。启动后确认自动检查开、自动下载关，将自动下载切到开并读回，再关闭。调用 `checkForUpdatesInBackground`，在发现 130 的回调后等一个主队列周期，确认 `canCheckForUpdates` 为真，再调用 `checkForUpdates`。替身收到 `showUpdateInFocus` 即通过，结束进程，不请求安装。
4. 用新的测试标识和匹配的签名清单重测，签名后把 130 改成 131，确认 Sparkle 拒绝。停止回环服务，清理测试偏好域和临时文件。另将正式清单和 ZIP 复制到空目录，仅修改 ZIP 的一个字节，运行离线验签命令并传入该目录，确认拒绝。

### 自动下载与退出安装

另用全新的随机标识和临时密钥复测安装。全程只替换临时目录内的测试包，不改正式应用、正式密钥或用户的 Pull 偏好。

1. 在两个可写子目录分别创建同名 Probe.app，构建号为 129 和 130。两者共用测试标识、公钥和回环清单地址，保留正式包的验签配置。编译时使用 SwiftPM 的框架头文件，运行时从 `@executable_path/../Frameworks` 加载正式包中已签名的 Sparkle 框架及助手。按正式包的本地签名方式签署两个测试包并检查嵌套签名。
2. 用 `ditto` 将 130 打成保留顶层应用目录的 ZIP。用官方 `generate_appcast` 指定临时密钥文件和回环下载地址，同时签署 ZIP 和清单。回环服务只提供这两个文件。
3. 启动 129，禁止应用激活，使用无界面驱动。确认默认自动检查开启、自动下载关闭，再启用自动下载并调用 `checkForUpdatesInBackground`。确认依次请求清单和 ZIP，收到下载完成及 `willInstallUpdateOnQuit` 回调。与 Pull 一样返回 `false`，不调用立即安装回调。
4. 等本轮检查结束，直接读取磁盘确认原路径仍是 129，再让应用正常退出。确认同一路径变为 130，执行 `codesign --verify --deep --strict`，并将 Info.plist、主程序和签名资源清单与目标包逐字节比较。停止服务，删除临时密钥、测试偏好域、缓存及测试目录。

以上两项隔离复测均已通过。安装测试实际完成了签名验证、下载和退出后原地替换。后台检查由测试程序主动触发，未等待定时调度，也未验证 Pull 界面、正式网络源、其他设备或升级后再次启动。
