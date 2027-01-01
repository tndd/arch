import AppKit
import ArchCore
import SwiftUI

/// メニューバーの項目とショートカット。
struct ArchCommands: Commands {
    let store: BrowserStore
    let showSettings: () -> Void

    var body: some Commands {
        updateCommands
        settingsCommands
        tabCommands
        printCommands
        findCommands
        navigationCommands
        spaceCommands
    }

    @CommandsBuilder
    private var updateCommands: some Commands {
        CommandGroup(after: .appInfo) {
            Button(L10n.string("menu.checkUpdates")) {
                store.checkForUpdates(userInitiated: true)
            }
            .disabled(store.isCheckingForUpdates)
        }
    }

    @CommandsBuilder
    private var settingsCommands: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(L10n.string("menu.settings")) {
                showSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
        }
    }

    @CommandsBuilder
    private var tabCommands: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(L10n.string("menu.newTab")) {
                store.presentCommandBar(mode: .newTab)
            }
            .keyboardShortcut("t", modifiers: .command)

            Button(L10n.string("menu.reopenClosedTab")) {
                _ = store.reopenLastClosedTab()
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(!store.canReopenClosedTab)

            Button(L10n.string("menu.focusURLBar")) {
                store.presentCommandBar(mode: .editCurrentURL)
            }
            .keyboardShortcut("l", modifiers: .command)

            Button(L10n.string("menu.toggleStockTab")) {
                store.togglePinActiveTab()
            }
            .keyboardShortcut("d", modifiers: .command)

            Button(L10n.string("menu.newFolder")) {
                store.beginNewFolderInline(parentFolderID: nil)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])

            Divider()

            Button(L10n.string("menu.closeOrSleepTab")) {
                store.closeActiveTab()
            }
            .keyboardShortcut("w", modifiers: .command)

            Button(L10n.string("menu.copyCurrentURL")) {
                store.copyCurrentURL()
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])

            Button(L10n.string("menu.openInSafari")) {
                store.openCurrentInSafari()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
        }
    }

    @CommandsBuilder
    private var printCommands: some Commands {
        CommandGroup(replacing: .printItem) {
            Button(L10n.string("menu.print")) {
                store.printActiveTab()
            }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(store.activeTab == nil)
        }
    }

    @CommandsBuilder
    private var findCommands: some Commands {
        CommandGroup(after: .textEditing) {
            Divider()

            Button(L10n.string("menu.findInPage")) {
                store.presentFindBar()
            }
            .keyboardShortcut("f", modifiers: .command)

            Button(L10n.string("menu.findNext")) {
                store.findNextInPage()
            }
            .keyboardShortcut("g", modifiers: .command)

            Button(L10n.string("menu.findPrevious")) {
                store.findPreviousInPage()
            }
            .keyboardShortcut("g", modifiers: [.command, .shift])
        }
    }

    @CommandsBuilder
    private var navigationCommands: some Commands {
        CommandMenu(L10n.string("menu.navigate")) {
            Button(L10n.string("menu.back")) {
                store.goBack()
            }
            .keyboardShortcut("[", modifiers: .command)

            Button(L10n.string("menu.forward")) {
                store.goForward()
            }
            .keyboardShortcut("]", modifiers: .command)

            Button(L10n.string("menu.reload")) {
                store.reloadActiveTab()
            }
            .keyboardShortcut("r", modifiers: .command)

            Button(L10n.string("menu.hardReload")) {
                store.reloadActiveTab(ignoringCache: true)
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])

            Button(L10n.string("menu.toggleMute")) {
                store.toggleMuteActiveTab()
            }
            .keyboardShortcut("m", modifiers: [.command, .option])

            Divider()

            Button(L10n.string("menu.zoomIn")) {
                store.zoomInActiveTab()
            }
            .keyboardShortcut("+", modifiers: .command)

            Button(L10n.string("menu.zoomInAlt")) {
                store.zoomInActiveTab()
            }
            .keyboardShortcut("=", modifiers: .command)

            Button(L10n.string("menu.zoomOut")) {
                store.zoomOutActiveTab()
            }
            .keyboardShortcut("-", modifiers: .command)

            Button(L10n.string("menu.actualSize")) {
                store.resetZoomActiveTab()
            }
            .keyboardShortcut("0", modifiers: .command)

            Divider()

            Button(L10n.string("menu.previousTab")) {
                store.selectRelativeTab(offset: -1)
            }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])

            Button(L10n.string("menu.nextTab")) {
                store.selectRelativeTab(offset: 1)
            }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])

            Button(L10n.string("menu.previousSpace")) {
                store.selectRelativeSpace(offset: -1)
            }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])

            Button(L10n.string("menu.nextSpace")) {
                store.selectRelativeSpace(offset: 1)
            }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])

            Divider()

            Button(store.activeSplit == nil ? L10n.tr("分割表示…") : L10n.tr("分割表示を閉じる")) {
                store.toggleSplit()
            }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(store.activeTab == nil)

            Button(L10n.tr("分割のもう一方へ移動")) {
                store.focusOtherSplitPane()
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(store.activeSplit == nil)

            Divider()

            Button(L10n.string("menu.toggleSidebar")) {
                withAnimation(.easeInOut(duration: 0.16)) {
                    store.toggleSidebar()
                }
            }
            .keyboardShortcut("s", modifiers: .command)

            Button(L10n.string("menu.libraryHistory")) {
                store.toggleLibraryDrawer(section: .history)
            }
            .keyboardShortcut("y", modifiers: .command)

            Button(L10n.string("menu.librarySpaces")) {
                store.toggleLibraryDrawer(section: .spaces)
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])

            Button(L10n.string("menu.libraryDownloads")) {
                store.toggleLibraryDrawer(section: .downloads)
            }
            .keyboardShortcut("l", modifiers: [.command, .option])

            Button(L10n.string("menu.toggleDarkMode")) {
                store.toggleDarkModeQuick()
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])

            Button(L10n.string("menu.toggleAdBlock")) {
                store.toggleAdBlockForCurrentSite()
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])

            Button(L10n.string("menu.translatePage")) {
                store.translator.toggleActiveTab()
            }
            .keyboardShortcut("t", modifiers: [.command, .option])
        }
    }

    @CommandsBuilder
    private var spaceCommands: some Commands {
        CommandMenu(L10n.string("menu.spaces")) {
            Button(L10n.string("menu.newSpace")) {
                store.editingSpaceID = nil
                store.isSpaceEditorPresented = true
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Button(L10n.string("menu.clearFlowTabs")) {
                store.clearTodayTabs()
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])

            Divider()

            ForEach(1...9, id: \.self) { index in
                Button(L10n.format("menu.switchToTab", index)) {
                    store.selectTabAtIndex(index)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .command)
            }

            Divider()

            ForEach(1...9, id: \.self) { index in
                Button(L10n.format("menu.switchToSpace", index)) {
                    store.selectSpaceAtIndex(index)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .control)
            }
        }
    }
}
