#if DEBUG || PON_LAB
    import AppKit
    import PonLayout

    /// Interact only with our process's own controls. The app has no access to user
    /// preferences in this mode. Window actions are also restricted to the fixtures.
    extension LiveChecks {
        func verifyInterface(_ first: Window, _ second: Window) async {
            let host = SettingsWindow(settings, gallery: true)
            let controller = StatusController(settings: settings, host: host, hub: hub)
            defer { host.window?.close() }
            guard let a = first.target, let b = second.target else { return check(false, "fixture IDs") }
            b.focus()
            _ = await within { SystemWindow.frontmost() == b }
            let menu = NSMenu()
            menu.autoenablesItems = false
            controller.menuNeedsUpdate(menu)
            func select(_ title: String) -> Bool {
                let i = menu.indexOfItem(withTitle: title)
                guard i >= 0, menu.item(at: i)?.isEnabled == true else { return false }
                menu.performActionForItem(at: i)
                return true
            }
            // Focus changes after opening the menu must not retarget its actions.
            a.focus()
            _ = await within { SystemWindow.frontmost() == a }
            let picked = select(Action.maximize.title)
            let landed = await within { second.frame == Tile.full.frame(self.area) }
            check(picked && landed && first.frame == start, "menu affects only the remembered target")
            controller.menuNeedsUpdate(menu)
            let restored = select(Action.undo.title)
            let back = await within { second.frame == self.other }
            check(restored && back && first.frame == start, "menu undo restores exact frame")
            let opened = select(L10n.text("app.menu.settings"))
            await pause(440)
            check(opened && host.window?.isVisible == true && host.navigation.pane == .home, "menu opens settings")
            for pane in Pane.allCases {
                let selected = await Self.press(pane.title)
                await pause(120)
                check(selected && host.navigation.pane == pane, "settings sidebar · " + pane.rawValue)
            }
            host.show(.shortcuts)
            await pause(200)
            let recording = await Self.press(L10n.text("settings.shortcuts.record.label", Action.center.title))
            await pause(200)
            let started = settings.recording == .center
            host.navigation.pane = .snap
            await pause(300)
            check(recording && started && settings.recording == nil, "shortcut recorder disarms after navigation")

            host.window?.close()
            await pause(130)
            check(host.window == nil && settings.recording == nil, "closing settings releases the window")
        }

        private static func press(_ label: String) async -> Bool {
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
                        if names.contains(label) {
                            return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                        }
                    }
                    let children = attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
                    for child in children where visit(child, depth: depth + 1) { return true }
                    return false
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
