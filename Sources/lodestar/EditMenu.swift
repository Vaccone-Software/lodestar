import AppKit

/// AppKit routes Cmd-X/C/V/A/Z through the main menu; an accessory app needs this hidden Edit menu for them.
enum EditMenu {
    static func make() -> NSMenu {
        let main = NSMenu(title: "Main")
        // AppKit treats the first main-menu item as the application menu and wants one there.
        let application = NSMenuItem(title: "Lodestar", action: nil, keyEquivalent: "")
        application.submenu = NSMenu(title: "Lodestar")
        main.addItem(application)

        let edit = NSMenu(title: "Edit")
        func add(_ title: String, _ action: Selector, _ key: String,
                 _ modifiers: NSEvent.ModifierFlags = [.command])
        {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            edit.addItem(item)
        }
        add("Undo", Selector(("undo:")), "z")
        add("Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        add("Cut", #selector(NSText.cut(_:)), "x")
        add("Copy", #selector(NSText.copy(_:)), "c")
        add("Paste", #selector(NSText.paste(_:)), "v")
        add("Select All", #selector(NSText.selectAll(_:)), "a")

        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }

    static func item(_ menu: NSMenu, keyEquivalent: String) -> NSMenuItem? {
        for item in menu.items {
            if item.keyEquivalent == keyEquivalent, item.action != nil {
                return item
            }
            if let sub = item.submenu, let found = self.item(sub, keyEquivalent: keyEquivalent) {
                return found
            }
        }
        return nil
    }

    static func install() {
        NSApplication.shared.mainMenu = make()
    }
}
