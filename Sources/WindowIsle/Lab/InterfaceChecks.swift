#if DEBUG || ISLE_LAB
    import AppKit

    /// Interact only with our process's own controls. The app has no access to user
    /// preferences in this mode. Window actions are also restricted to the fixtures.
    extension LiveChecks {
        func verifyInterface(_ first: Window, _ second: Window, display: CGDirectDisplayID) async {
            let host = SettingsWindow(settings, gallery: true)
            let menu = StatusController(settings: settings, host: host, hub: hub)
            defer {
                host.window?.close()
                menu.testPopover.close()
            }
            guard let a = first.target, let b = second.target else { return check(false, "fixture IDs") }
            b.focus()
            _ = await within { SystemWindow.frontmost() == b }
            await pause(520)
            menu.testShow()
            await pause(410)
            check(
                menu.testPopover.isShown && menu.testTarget == b,
                "status popover remembers previously focused window")
            let picked = await Self.press("左半屏", popover: menu.testPopover)
            let landed = await within { second.frame == Tile.left.frame(self.area) }
            check(picked && landed && first.frame == start, "left tile button affects only the remembered target")
            await pause(500)
            if menu.testPopover.isShown { menu.testPopover.close() }
            menu.testShow()
            await pause(370)
            let restored = await Self.press("撤销", popover: menu.testPopover)
            let back = await within { second.frame == self.other }
            check(restored && back && first.frame == start, "popover undo restores exact frame")
            if menu.testPopover.isShown { menu.testPopover.close() }
            first.apply(Tile.left.frame(area))
            second.apply(Tile.right.frame(area))
            await pause(300)
            menu.testShow()
            await pause(350)
            let opened = await Self.press("设置…", popover: menu.testPopover)
            await pause(440)
            check(
                opened && host.window?.isVisible == true && host.navigation.pane == .home, "popover opens settings")
            if !opened {
                menu.testPopover.close()
                host.show(.home)
                await pause(300)
            }
            for pane in Pane.allCases {
                let selected = await Self.press(pane.rawValue)
                await pause(120)
                check(selected && host.navigation.pane == pane, "settings sidebar · " + pane.rawValue)
            }
            let paused = await Self.press("暂停窗屿")
            await pause(200)
            let stopped = settings.paused
            let resumed = await Self.press("恢复运行")
            await pause(200)
            check(paused && stopped && resumed && !settings.paused, "pause and resume controls")
            settings.paused = false
            host.show(.shortcuts)
            await pause(200)
            let recording = await Self.press("录制居中快捷键")
            await pause(200)
            let started = settings.recording == .center
            host.navigation.pane = .library
            await pause(300)
            check(recording && started && settings.recording == nil, "shortcut recorder disarms after navigation")

            let opening = await Self.press("选择窗口…")
            await pause(600)
            let edited = await Self.press("AXTextField", setText: "并肩阅读")
            await pause(160)
            let saved = await Self.press("保存 2 扇窗口")
            await pause(450)
            check(
                opening && edited && saved && settings.library.layouts.first?.slots.count == 2,
                "layout sheet reads and stores both split windows")
            if let sheet = host.window?.attachedSheet { host.window?.endSheet(sheet) }
            if settings.library.layouts.isEmpty {
                let choices = LayoutLibrary.candidates(on: display, options: settings.options, titles: true)
                settings.library.save(name: "并肩阅读", choices: choices, area: area, spacing: 10)
            }
            guard let layout = settings.library.layouts.first else { return check(false, "no saved layout") }
            first.apply(start)
            second.apply(other)
            await pause(250)
            let applied = await Self.press("应用")
            let matching = await within {
                first.frame == Tile.left.frame(self.area) && second.frame == Tile.right.frame(self.area)
            }
            check(applied && matching, "saved layout restores both real windows")
            hub.tiling.placement.undo()
            await pause(150)
            check(first.frame == start && second.frame == other, "layout undo restores both previous positions")
            settings.options.ignored = [a.owner?.bundleIdentifier ?? ""]
            hub.tiling.placement.recall(layout, display: display)
            check(
                first.frame == start && second.frame == other && settings.library.message?.contains("缺少") == true,
                "missing or excluded app aborts before moving any window")
            settings.options.ignored = []
            let openedGuide = await Self.press("操作指南")
            await pause(450)
            let isOpen = host.window?.attachedSheet != nil
            let done = await Self.press("完成")
            await pause(350)
            check(openedGuide && isOpen && done && host.window?.attachedSheet == nil, "guide opens and dismisses")
            host.window?.close()
            await pause(130)
            check(host.window == nil && settings.recording == nil, "closing settings releases the window")
        }

        private static func press(_ label: String, setText: String? = nil, popover: NSPopover? = nil) async -> Bool
        {
            do {
                let app = SystemWindow.application(getpid(), timeout: 1)
                var controls: [String] = []
                var seen = Set<CFHashCode>()
                func visit(_ item: AXUIElement, depth: Int) -> Bool {
                    var pid: pid_t = 0
                    guard depth < 24, AXUIElementGetPid(item, &pid) == .success, pid == getpid(),
                        seen.insert(CFHash(item)).inserted
                    else { return false }
                    AXUIElementSetMessagingTimeout(item, 0.4)
                    let role = attribute(item, "AXRole") as? String ?? "?"
                    if ["AXButton", "AXMenuButton", "AXCheckBox", "AXTextField"].contains(role) {
                        let names = ["AXTitle", "AXDescription", "AXHelp", "AXIdentifier"].compactMap {
                            attribute(item, $0) as? String
                        }
                        controls.append(role + ":" + names.joined(separator: "/"))
                        if let setText, label == role {
                            return AXUIElementSetAttributeValue(item, "AXValue" as CFString, setText as CFString)
                                == .success
                        }
                        if names.contains(label) {
                            return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                        }
                    }
                    let children = attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
                    for child in children where visit(child, depth: depth + 1) { return true }
                    return false
                }
                if let window = popover?.contentViewController?.view.window {
                    let point = flip(window.frame).center
                    var hit: AXUIElement?
                    let result = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
                    for _ in 0..<16 {
                        guard let node = hit, attribute(node, "AXRole") as? String != "AXApplication" else { break }
                        if visit(node, depth: 0) { return true }
                        hit = node.element("AXParent")
                    }
                    print("popover AX hit \(result.rawValue) frame=\(window.frame)")
                }
                for item in attribute(app, "AXWindows") as? [AXUIElement] ?? [] where visit(item, depth: 0) {
                    return true
                }
                print("UI lookup \(label): \(controls.prefix(25))")
                return false
            }
        }
    }
#endif
