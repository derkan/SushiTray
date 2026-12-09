import Cocoa
import SwiftUI
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var statusBarHosting: NSHostingView<StatusBarView>!
    private var statusCardHosting: NSHostingView<ServerStatusCard>?
    private var settingsWindow: NSWindow?
    private var logWindow: NSWindow?

    private let serverManager = ServerManager.shared
    private let config = AppConfig.shared

    private var modelsMenu = NSMenu(title: "Models")
    private var agentsMenu = NSMenu(title: "Agents")

    private var openChatMenuItem: NSMenuItem!
    private var serverPageItems: [NSMenuItem] = []
    private var modelsMenuItem: NSMenuItem!
    private var agentsMenuItem: NSMenuItem!
    private var displayedModels: [SushiModel] = []
    private var modelBadges: [String: [String]] = [:]
    private var modelsSource: ModelsClient.Source = .disk
    private var modelsError: String?
    private var selectedModelID: String?
    private var modelsRefreshTask: Task<Void, Never>?
    private var liveModelsSessionID: UUID?
    private var modelActionTask: Task<Void, Never>?
    private var modelAction: (id: String, kind: ModelsClient.Action)?
    private var modelActionError: String?
    private var modelActionSessionID: UUID?
    private var nextModelsRefresh = Date.distantPast
    private var isStatusMenuOpen = false
    private var visibleModelRows = 1
    private var isPresentingUpdateReport = false
    /// Pack download jobs by repo, from `/v1/downloads`.
    private var packDownloads: [String: ModelsClient.PackDownload] = [:]
    private var packDownloadsTask: Task<Void, Never>?
    private var packUpdateError: String?
    /// Models unloaded for an update (Sushi refuses to update a loaded pack), by repo; reloaded when it lands.
    private var reloadAfterPackUpdate: [String: String] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        setupStatusBar()
        serverManager.onTick = { [weak self] in
            guard let self else { return }
            self.updateMainMenuLabels()
            if self.serverManager.isRunning, Date() >= self.nextModelsRefresh {
                self.refreshModelsAsync()
            }
        }
        serverManager.prepareLogTail(command: config.serveCommand)
        serverManager.startTicking()
        updateSelectedModelFromCommand()
        refreshModelsAsync()
        updateMainMenuLabels()
        if config.autoStartServer {
            serverManager.start(command: config.serveCommand, applyWiredMemoryLimits: config.applyWiredMemoryLimits)
            updateMainMenuLabels()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.refreshModelsAsync()
            }
        }
        if config.checkForUpdates {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                self?.checkForUpdates(interactive: false)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        serverManager.stopTicking()
        serverManager.stopSynchronously()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        serverManager.stopSynchronously()
    }

    // MARK: - Status Bar

    /// Accessory apps have no system Edit menu; without it Cmd/Ctrl C-V never reach text views.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        guard let button = statusItem.button else { return }
        button.image = nil
        button.title = ""
        button.toolTip = "SushiTray"

        statusBarHosting = NSHostingView(rootView: StatusBarView(serverManager: serverManager))
        statusBarHosting.appearance = NSAppearance(named: .darkAqua)
        button.addSubview(statusBarHosting)
        pinStatusBarHosting(statusBarHosting, to: button)

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false

        let card = NSHostingView(rootView: ServerStatusCard(snapshot: .init()))
        card.frame = NSRect(x: 0, y: 0, width: ServerStatusCard.width, height: ServerStatusCard.height)
        let cardItem = NSMenuItem()
        cardItem.view = card
        menu.addItem(cardItem)
        menu.addItem(.separator())
        statusCardHosting = card

        openChatMenuItem = NSMenuItem(
            title: "Chat",
            action: #selector(openChat),
            keyEquivalent: ""
        )
        openChatMenuItem.target = self
        openChatMenuItem.view = ExternalLinkMenuItemView(item: openChatMenuItem)
        openChatMenuItem.isHidden = true
        menu.addItem(openChatMenuItem)

        let dashboardItem = NSMenuItem(title: "Dashboard", action: #selector(openServerPage(_:)), keyEquivalent: "")
        dashboardItem.target = self
        dashboardItem.view = ExternalLinkMenuItemView(item: dashboardItem)
        dashboardItem.representedObject = "/"
        dashboardItem.isEnabled = false
        serverPageItems.append(dashboardItem)
        menu.addItem(dashboardItem)

        modelsMenuItem = NSMenuItem(title: "Models", action: nil, keyEquivalent: "")
        modelsMenu.delegate = self
        modelsMenuItem.submenu = modelsMenu
        menu.addItem(modelsMenuItem)

        agentsMenuItem = NSMenuItem(title: "Agents", action: nil, keyEquivalent: "")
        agentsMenu.delegate = self
        agentsMenuItem.submenu = agentsMenu
        menu.addItem(agentsMenuItem)

        menu.addItem(.separator())

        let logItem = NSMenuItem(
            title: "Server Log",
            action: #selector(showLog),
            keyEquivalent: "l"
        )
        logItem.target = self
        menu.addItem(logItem)

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(showSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        let updatesItem = NSMenuItem(
            title: "Check for Updates…",
            action: #selector(checkForUpdatesMenu),
            keyEquivalent: ""
        )
        updatesItem.target = self
        menu.addItem(updatesItem)

        let aboutItem = NSMenuItem(
            title: "About SushiTray",
            action: #selector(showAbout),
            keyEquivalent: ""
        )
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit SushiTray",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        updateMainMenuLabels()
    }

    private func pinStatusBarHosting(_ hosting: NSView, to button: NSStatusBarButton) {
        hosting.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 2),
            hosting.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -2),
            hosting.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ])
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem.menu, !isStatusMenuOpen else { return }
        visibleModelRows = ServerStatusCard.visibleModelRows(for: displayedModels.count)
        statusCardHosting?.setFrameSize(NSSize(
            width: ServerStatusCard.width,
            height: ServerStatusCard.height(visibleModelRows: visibleModelRows)
        ))
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === statusItem.menu {
            isStatusMenuOpen = true
            updateMainMenuLabels()
            refreshModelsAsync()
        } else if menu === modelsMenu {
            rebuildModelsMenu()
            refreshModelsAsync()
        } else if menu === agentsMenu {
            rebuildAgentsMenu()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === statusItem.menu { isStatusMenuOpen = false }
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for entry in menu.items where entry.view is ExternalLinkMenuItemView {
            entry.view?.needsDisplay = true
        }
    }

    // MARK: - Actions

    private func startServer() {
        guard !serverManager.isRunning, !serverManager.isStarting, !serverManager.isUpdatingSushi else { return }
        serverManager.start(command: config.serveCommand, applyWiredMemoryLimits: config.applyWiredMemoryLimits)
        updateMainMenuLabels()
        // Refresh models shortly after start
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.refreshModelsAsync()
        }
    }

    private func stopServer() {
        guard serverManager.isRunning, !serverManager.isUpdatingSushi else { return }
        serverManager.stop { [weak self] in
            self?.updateMainMenuLabels()
        }
    }

    @objc private func openChat() {
        guard let url = serverManager.chatURL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openServerPage(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String,
              let url = serverManager.pageURL(path: path) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func copyPackUpdate(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
    }

    @objc private func startPackUpdateMenu(_ sender: NSMenuItem) {
        guard let repo = sender.representedObject as? String else { return }
        startPackUpdate(repo: repo)
    }

    @objc private func launchAgent(_ sender: NSMenuItem) {
        guard let agent = sender.representedObject as? String else { return }
        let tokens = CommandTokenizer.tokenize(config.serveCommand)
        guard let first = tokens.first,
              let binary = SushiBinary.resolve(fromCommandToken: first)
        else {
            let alert = NSAlert()
            alert.messageText = "sushi not found"
            alert.informativeText = "Install with: brew install beamivalice/tap/sushi"
            alert.runModal()
            return
        }

        let workingDirectory = AgentLauncher.chooseWorkingDirectory(
            agent: agent,
            startingDirectory: config.lastAgentWorkingDirectory
        )
        config.lastAgentWorkingDirectory = workingDirectory

        let conn = serverManager.connection ?? config.connection
        let base = conn.url(path: "")
            ?? URL(string: "http://127.0.0.1:12345")!
        var modelID: String?
        if let path = ServeCommandParser.modelPath(from: tokens) {
            modelID = (path as NSString).lastPathComponent
        }

        var terminal = config.preferredTerminal
        if !terminal.isInstalled {
            terminal = PreferredTerminal.default
        }

        AgentLauncher.launch(
            agent: agent,
            sushiBinary: binary,
            baseURL: base,
            modelID: modelID,
            workingDirectory: workingDirectory,
            terminal: terminal
        )
    }

    @objc private func showSettings() {
        if let window = settingsWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            window.makeFirstResponder(nil)
            return
        }

        let view = SettingsView(
            config: config,
            serverManager: serverManager,
            onShowLog: { [weak self] in self?.showLog() }
        )
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "SushiTray Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.center()
        window.isReleasedWhenClosed = false
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(nil)
    }

    @objc private func showLog() {
        if let window = logWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        serverManager.prepareLogTail(command: config.serveCommand)
        let view = LogView(logTailer: serverManager.logTailer, config: config)
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "Sushi Server Log"
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        window.setContentSize(NSSize(width: 760, height: 480))
        window.setFrameAutosaveName("SushiTrayLogWindow")
        window.center()
        window.isReleasedWhenClosed = false
        logWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func checkForUpdatesMenu() {
        checkForUpdates(interactive: true)
    }

    @objc private func showAbout() {
        let binary = CommandTokenizer.tokenize(config.serveCommand).first
            .flatMap { SushiBinary.resolve(fromCommandToken: $0) }
        Task { @MainActor in
            let version: String?
            if let binary { version = await UpdateChecker.installedSushiVersion(binary: binary) }
            else { version = nil }
            presentAbout(sushiVersion: version)
        }
    }

    private func presentAbout(sushiVersion: String?) {
        let alert = NSAlert()
        alert.messageText = "SushiTray"
        alert.informativeText =
            "Menu bar controller for the sushi AI server.\nSushiTray: \(UpdateChecker.appVersion)\nSushi: \(sushiVersion ?? "Not available")"
        alert.alertStyle = .informational

        let repoURL = URL(string: "https://github.com/derkan/SushiTray")!
        let linkField = NSTextField(labelWithString: "")
        linkField.isSelectable = true
        linkField.allowsEditingTextAttributes = true
        linkField.attributedStringValue = NSAttributedString(
            string: repoURL.absoluteString,
            attributes: [
                .link: repoURL,
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
                .foregroundColor: NSColor.linkColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ]
        )
        linkField.sizeToFit()
        alert.accessoryView = linkField

        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// Checks sushi CLI + SushiTray GitHub releases. When `interactive`, always shows a result alert.
    private func checkForUpdates(interactive: Bool) {
        Task { @MainActor in
            guard !isPresentingUpdateReport else { return }
            let report = await UpdateChecker.check()
            await presentUpdateReport(report, interactive: interactive)
        }
    }

    @MainActor
    private func presentUpdateReport(_ report: UpdateChecker.Report, interactive: Bool) async {
        guard !isPresentingUpdateReport, report.hasAnyUpdate || interactive else { return }
        isPresentingUpdateReport = true
        defer { isPresentingUpdateReport = false }
        if !report.hasAnyUpdate {
            let alert = NSAlert()
            alert.messageText = "You’re up to date"
            alert.informativeText = report.summary
            alert.alertStyle = .informational
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }

        let alert = NSAlert()
        alert.messageText = "Updates available"
        alert.informativeText = report.summary + "\n\nUpdate now via Homebrew when possible?"
        if report.sushiNeedsUpdate, serverManager.isRunning || serverManager.isStarting {
            alert.informativeText += "\n\nThe server will stop and restart after the update attempt."
        }
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Update")
        alert.addButton(withTitle: "Later")
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        await runUpdateFlow(report: report)
    }

    @MainActor
    private func runUpdateFlow(report: UpdateChecker.Report) async {
        let restartServer = report.sushiNeedsUpdate && (serverManager.isRunning || serverManager.isStarting)
        serverManager.isUpdatingSushi = report.sushiNeedsUpdate
        updateMainMenuLabels()
        let progress = makeUpdateProgressAlert()
        if restartServer {
            progress.informativeText = "Stopping the server before installing updates."
            progress.layout()
        }
        let progressWindow = progress.window
        progressWindow.center()
        progressWindow.level = NSWindow.Level.modalPanel
        NSApp.activate(ignoringOtherApps: true)
        progressWindow.makeKeyAndOrderFront(nil)

        if report.sushiNeedsUpdate {
            await withCheckedContinuation { continuation in
                serverManager.stop { continuation.resume() }
            }
            if restartServer {
                progress.informativeText = "Installing updates. This may take a minute."
                progress.layout()
            }
        }

        let result = await UpdateChecker.applyUpdates(from: report)
        serverManager.isUpdatingSushi = false

        var bodyLines = result.summaryLines
        if restartServer {
            progressWindow.orderOut(nil)
            await withCheckedContinuation { continuation in
                serverManager.start(
                    command: config.serveCommand,
                    applyWiredMemoryLimits: config.applyWiredMemoryLimits
                ) {
                    continuation.resume()
                }
            }
            if serverManager.isRunning {
                bodyLines.append("Server restarted.")
            } else if let error = serverManager.errorMessage {
                bodyLines.append("Server restart failed: \(error)")
            }
        }
        updateMainMenuLabels()
        progressWindow.orderOut(nil)

        let done = NSAlert()
        done.messageText = updateResultTitle(result)
        done.informativeText = bodyLines.isEmpty ? "Done." : bodyLines.joined(separator: "\n")
        done.alertStyle = result.hasFailure || (restartServer && !serverManager.isRunning)
            ? .warning : .informational

        if result.appUpdated {
            done.addButton(withTitle: "Relaunch SushiTray")
            done.addButton(withTitle: "OK")
            let response = done.runModal()
            if response == .alertFirstButtonReturn {
                UpdateChecker.relaunchApp()
            }
        } else {
            done.addButton(withTitle: "OK")
            done.runModal()
        }
    }

    @MainActor
    private func makeUpdateProgressAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Updating…"
        alert.informativeText = "Installing updates. This may take a minute."
        alert.alertStyle = .informational
        let indicator = NSProgressIndicator(
            frame: NSRect(x: 0, y: 0, width: 260, height: 16)
        )
        indicator.style = .bar
        indicator.isIndeterminate = true
        indicator.startAnimation(nil)
        alert.accessoryView = indicator
        // Showing the window directly bypasses runModal's alert layout.
        alert.layout()
        for button in alert.buttons {
            button.isEnabled = false
            button.isHidden = true
        }
        return alert
    }

    private func updateResultTitle(_ result: UpdateChecker.UpdateResult) -> String {
        if result.hasFailure, result.hasSuccess {
            return "Partially updated"
        }
        if result.hasFailure {
            return "Update failed"
        }
        return "Update complete"
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    @objc private func selectModel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        selectedModelID = id
        let path = ModelDiscovery.path(forModelID: id, command: config.serveCommand)
        config.setModel(path)
        rebuildModelsMenu()
    }

    // MARK: - Menu builders

    private func updateMainMenuLabels() {
        if let modelActionSessionID, modelActionSessionID != serverManager.sessionIdentifier {
            modelActionTask?.cancel()
            modelActionTask = nil
            modelAction = nil
            modelActionError = nil
            self.modelActionSessionID = nil
        }
        updateStatusCard()
        for item in serverPageItems {
            item.isEnabled = serverManager.isReady
            (item.view as? NSButton)?.isEnabled = item.isEnabled
        }
        openChatMenuItem.isHidden = !serverManager.isReady
        openChatMenuItem.isEnabled = serverManager.isReady
        (openChatMenuItem.view as? NSButton)?.isEnabled = openChatMenuItem.isEnabled
        openChatMenuItem.toolTip = serverManager.chatURL?.absoluteString
    }

    private var hasLiveModels: Bool {
        serverManager.isRunning && liveModelsSessionID == serverManager.sessionIdentifier
    }

    private var canChangeModels: Bool {
        hasLiveModels && !serverManager.isUpdatingSushi && modelAction == nil
    }

    private func changeModel(_ id: String, action: ModelsClient.Action) {
        guard canChangeModels, let connection = serverManager.connection,
              let model = displayedModels.first(where: { $0.id == id }),
              ModelsClient.state(of: model).action == action else { return }
        let sessionID = serverManager.sessionIdentifier
        modelActionSessionID = sessionID
        modelAction = (id, action)
        modelActionError = nil
        nextModelsRefresh = .distantPast
        updateStatusCard()

        modelActionTask = Task { @MainActor [weak self] in
            var failure: String?
            do {
                try await ModelsClient.perform(action, modelID: id, connection: connection)
            } catch {
                failure = "\(action.rawValue.capitalized) failed. \(error.localizedDescription)"
            }
            guard let self, !Task.isCancelled, self.serverManager.sessionIdentifier == sessionID else { return }
            await self.refreshModelsAsync(force: true).value
            guard !Task.isCancelled, self.serverManager.sessionIdentifier == sessionID else { return }
            self.modelActionTask = nil
            self.modelAction = nil
            self.modelActionError = failure
            self.updateStatusCard()
        }
    }

    private func updateStatusCard() {
        guard isStatusMenuOpen else { return }
        var snapshot = ServerStatusCard.Snapshot()
        snapshot.running = serverManager.isRunning
        snapshot.starting = serverManager.isStarting
        snapshot.canControlServer = !serverManager.isUpdatingSushi
        snapshot.ready = serverManager.isReady
        snapshot.modelState = serverManager.errorMessage == nil ? serverManager.modelState : .error
        snapshot.prefilling = serverManager.isPrefilling
        snapshot.prefillProgress = serverManager.prefillProgress
        snapshot.decoding = serverManager.isDecoding
        snapshot.metricsError = serverManager.errorMessage ?? serverManager.metricsError
        snapshot.models = displayedModels
        if snapshot.models.isEmpty, snapshot.running, !snapshot.ready, !hasLiveModels,
           let selected = ServeCommandParser.modelPath(from: CommandTokenizer.tokenize(config.serveCommand)) {
            snapshot.models = [SushiModel(id: (selected as NSString).lastPathComponent)]
        }
        snapshot.hasLiveModels = hasLiveModels
        snapshot.canChangeModels = canChangeModels
        snapshot.modelAction = modelAction
        snapshot.modelActionError = modelActionError
        snapshot.apiURL = (serverManager.connection ?? config.connection).url(path: "/v1")
        snapshot.memoryMB = serverManager.serverMemoryMB
        snapshot.decode = serverManager.genTokensPerSecond
        snapshot.prefill = serverManager.prefillTokensPerSecond
        snapshot.gpuMHz = serverManager.gpuClockMHz
        snapshot.gpuPercent = serverManager.gpuUtilization.map { $0 * 100 }
        snapshot.history = serverManager.isRunning ? serverManager.decodeHistory : []
        snapshot.previousPrefill = serverManager.previousPrefillTokensPerSecond
        snapshot.gpuClockMaxMHz = serverManager.gpuClockMaxMHz
        snapshot.context = serverManager.contextUsage
        snapshot.stats = serverManager.requestStats
        snapshot.modelBadges = modelBadges
        snapshot.lastModelToLoad = lastModelToLoad
        snapshot.packDownloads = packDownloads
        snapshot.packUpdateError = packUpdateError
        statusCardHosting?.rootView = ServerStatusCard(
            snapshot: snapshot,
            visibleModelRows: visibleModelRows,
            onModelAction: { [weak self] id, action in self?.changeModel(id, action: action) },
            onStartServer: { [weak self] in self?.startServer() },
            onStopServer: { [weak self] in self?.stopServer() },
            onLoadLastModel: { [weak self] in self?.loadLastModel() },
            onPackUpdate: { [weak self] repo in self?.startPackUpdate(repo: repo) }
        )
    }

    /// The last used model, when the server is up with nothing loaded or loading.
    private var lastModelToLoad: String? {
        guard hasLiveModels, modelAction == nil, let id = config.lastLoadedModelID,
              let model = displayedModels.first(where: { $0.id == id }),
              ModelsClient.state(of: model).action == .load,
              !displayedModels.contains(where: { [.ready, .loading].contains(ModelsClient.state(of: $0)) })
        else { return nil }
        return model.id
    }

    private func loadLastModel() {
        guard let id = lastModelToLoad else { return }
        changeModel(id, action: .load)
    }

    private func rebuildModelsMenu() {
        modelsMenu.removeAllItems()

        if let err = modelsError {
            let note = NSMenuItem(title: "(\(err))", action: nil, keyEquivalent: "")
            note.isEnabled = false
            modelsMenu.addItem(note)
        }

        if modelsSource == .disk {
            let note = NSMenuItem(title: "(from disk)", action: nil, keyEquivalent: "")
            note.isEnabled = false
            modelsMenu.addItem(note)
        } else if modelsSource == .cache {
            let note = NSMenuItem(title: "(cached)", action: nil, keyEquivalent: "")
            note.isEnabled = false
            modelsMenu.addItem(note)
        }

        if displayedModels.isEmpty {
            let empty = NSMenuItem(
                title: "(no models yet — start server)",
                action: nil,
                keyEquivalent: ""
            )
            empty.isEnabled = false
            modelsMenu.addItem(empty)
            return
        }

        for model in displayedModels {
            var title = model.displayName
            if model.loaded == true || model.state == "ready" {
                title += " • loaded"
            }
            let item = NSMenuItem(
                title: title,
                action: #selector(selectModel(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = model.id
            if model.id == selectedModelID
                || config.serveCommand.contains(model.id)
            {
                item.state = .on
            }
            modelsMenu.addItem(item)
            if let update = model.packUpdate, !update.latest.isEmpty {
                let item: NSMenuItem
                if let repo = update.repo, let job = packDownloads[repo], job.isActive {
                    let pct = job.fraction.map { " \(Int($0 * 100))%" } ?? "…"
                    item = NSMenuItem(title: "Updating to \(update.latest)\(pct)", action: nil, keyEquivalent: "")
                    item.isEnabled = false
                } else if let repo = update.repo, canChangeModels {
                    item = NSMenuItem(
                        title: "Update to \(update.latest) (you have \(update.current))",
                        action: #selector(startPackUpdateMenu(_:)), keyEquivalent: ""
                    )
                    item.target = self
                    item.representedObject = repo
                } else if !update.command.isEmpty {
                    item = NSMenuItem(
                        title: "Pack \(update.latest) available — copy update command",
                        action: #selector(copyPackUpdate(_:)), keyEquivalent: ""
                    )
                    item.target = self
                    item.representedObject = update.command
                } else {
                    continue
                }
                item.toolTip = "Installed: \(update.current). \(update.command)"
                item.indentationLevel = 1
                modelsMenu.addItem(item)
            }
        }
    }

    private func rebuildAgentsMenu() {
        agentsMenu.removeAllItems()

        let tokens = CommandTokenizer.tokenize(config.serveCommand)
        let binary = tokens.first.flatMap { SushiBinary.resolve(fromCommandToken: $0) }
        let agents = AgentsCatalog.list(sushiBinary: binary)

        if binary == nil {
            let note = NSMenuItem(
                title: "(sushi not found)",
                action: nil,
                keyEquivalent: ""
            )
            note.isEnabled = false
            agentsMenu.addItem(note)
            return
        }

        if !serverManager.isRunning {
            let note = NSMenuItem(
                title: "(start server to connect)",
                action: nil,
                keyEquivalent: ""
            )
            note.isEnabled = false
            agentsMenu.addItem(note)
        }

        for agent in agents {
            let item = NSMenuItem(
                title: agent,
                action: #selector(launchAgent(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = agent
            item.isEnabled = binary != nil
            item.toolTip = "sushi launch \(agent)"
            agentsMenu.addItem(item)
        }
    }

    // MARK: - Models refresh

    @discardableResult
    private func refreshModelsAsync(force: Bool = false) -> Task<Void, Never> {
        if let modelsRefreshTask {
            if !force { return modelsRefreshTask }
            modelsRefreshTask.cancel()
        }
        let modelPending = serverManager.isRunning && (
            modelAction != nil || serverManager.modelState == nil || serverManager.modelState == .loading
        )
        nextModelsRefresh = Date().addingTimeInterval(modelPending ? 1 : 5)
        let running = serverManager.isRunning
        let sessionID = serverManager.sessionIdentifier
        let connection = serverManager.connection ?? config.connection
        let command = config.serveCommand
        let cached = config.loadCachedModels()

        let task = Task { @MainActor [weak self] in
            let result = await ModelsClient.resolve(
                isRunning: running,
                connection: connection,
                command: command,
                cached: cached
            )
            guard let self, !Task.isCancelled else { return }
            self.modelsRefreshTask = nil
            guard self.serverManager.sessionIdentifier == sessionID,
                  self.serverManager.isRunning == running,
                  (self.serverManager.connection ?? self.config.connection) == connection else { return }
            let changed = self.displayedModels != result.models
                || self.modelsSource != result.source || self.modelsError != result.errorMessage
            self.displayedModels = result.models
            self.modelsSource = result.source
            self.modelsError = result.errorMessage
            self.liveModelsSessionID = result.source == .api ? sessionID : nil
            self.modelBadges = Self.badges(for: result.models)
            if result.source == .api {
                if let ready = result.models.first(where: { ModelsClient.state(of: $0) == .ready }) {
                    self.config.lastLoadedModelID = ready.id
                }
                self.serverManager.updateModelState(models: result.models)
                if result.models != cached { self.config.saveCachedModels(result.models) }
                self.notifyPackUpdates(result.models)
                self.refreshPackDownloads(connection: connection)
            }
            if changed { self.rebuildModelsMenu() }
            self.updateStatusCard()
        }
        modelsRefreshTask = task
        return task
    }

    // MARK: - Model pack updates

    /// Start the web Models ▸ Available "Update" for an installed pack via `POST /v1/downloads`.
    /// Sushi refuses to update a loaded pack, so a loaded model is unloaded first and reloaded once the update lands.
    private func startPackUpdate(repo: String) {
        guard canChangeModels, let connection = serverManager.connection,
              packDownloads[repo]?.isActive != true else { return }
        let model = displayedModels.first { $0.packUpdate?.repo == repo }
        let loaded = model.map { ModelsClient.state(of: $0) != .unloaded } ?? false
        packUpdateError = nil
        packDownloads[repo] = ModelsClient.PackDownload(repo: repo, phase: "queued")
        rebuildModelsMenu()
        updateStatusCard()
        Task { @MainActor [weak self] in
            do {
                if loaded, let id = model?.id {
                    try await ModelsClient.perform(.unload, modelID: id, connection: connection)
                    self?.reloadAfterPackUpdate[repo] = id
                    self?.nextModelsRefresh = .distantPast
                }
                try await ModelsClient.startDownload(repo: repo, connection: connection)
            } catch {
                self?.packDownloads[repo] = nil
                self?.packUpdateError = "Update failed. \(error.localizedDescription)"
                self?.reloadPackUpdatedModel(repo: repo, connection: connection)
            }
            self?.refreshPackDownloads(connection: connection)
        }
    }

    private func reloadPackUpdatedModel(repo: String, connection: ServeCommandParser.Connection) {
        guard let id = reloadAfterPackUpdate.removeValue(forKey: repo) else { return }
        Task { @MainActor [weak self] in
            try? await ModelsClient.perform(.load, modelID: id, connection: connection)
            self?.nextModelsRefresh = .distantPast
        }
    }

    /// Poll the download queue while a listed model has an update or a download runs.
    private func refreshPackDownloads(connection: ServeCommandParser.Connection) {
        let wanted = displayedModels.contains { $0.packUpdate?.repo != nil }
            || packDownloads.values.contains(where: \.isActive)
        guard wanted, packDownloadsTask == nil else {
            if !wanted, !packDownloads.isEmpty { packDownloads = [:] }
            return
        }
        packDownloadsTask = Task { @MainActor [weak self] in
            let jobs = try? await ModelsClient.fetchDownloads(connection: connection)
            guard let self else { return }
            self.packDownloadsTask = nil
            guard let jobs else { return }
            var latest: [String: ModelsClient.PackDownload] = [:]
            for job in jobs { latest[job.repo] = job }
            let finished = latest.values.filter { job in
                !job.isActive && self.packDownloads[job.repo]?.isActive == true
            }
            if latest != self.packDownloads {
                self.packDownloads = latest
                for job in finished {
                    let reloads = self.reloadAfterPackUpdate[job.repo] != nil
                    if job.phase == "failed" { self.packUpdateError = "Update of \(job.repo) failed; see Server Log." }
                    else if job.phase == "done" {
                        self.postNotification(title: "Model updated", body: reloads
                            ? "\(job.repo) is up to date; reloading it."
                            : "\(job.repo) is up to date. Load it to use the new version.")
                    }
                    self.reloadPackUpdatedModel(repo: job.repo, connection: connection)
                }
                if !finished.isEmpty { self.nextModelsRefresh = .distantPast }
                self.rebuildModelsMenu()
                self.updateStatusCard()
            }
            if latest.values.contains(where: \.isActive) {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self.refreshPackDownloads(connection: connection)
            }
        }
    }

    /// One system notification per pack revision.
    private func notifyPackUpdates(_ models: [SushiModel]) {
        let key = "notifiedPackUpdates"
        var seen = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        var fresh: [SushiModel] = []
        for model in models {
            guard let update = model.packUpdate, !update.latest.isEmpty else { continue }
            if seen.insert("\(update.repo ?? model.id)@\(update.latest)").inserted { fresh.append(model) }
        }
        guard !fresh.isEmpty else { return }
        UserDefaults.standard.set(Array(seen).sorted(), forKey: key)
        for model in fresh {
            guard let update = model.packUpdate else { continue }
            postNotification(
                title: "Model update available",
                body: "\(model.displayName) \(update.latest) is available (you have \(update.current)). Update it from SushiTray ▸ Models."
            )
        }
    }

    private func postNotification(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    private static func badges(for models: [SushiModel]) -> [String: [String]] {
        let settings = ModelSettings.load()
        var badges: [String: [String]] = [:]
        for model in models {
            if let saved = ModelSettings.settings(forModelID: model.id, in: settings) {
                badges[model.id] = ModelSettings.badges(saved)
            }
        }
        return badges
    }

    private func updateSelectedModelFromCommand() {
        let tokens = CommandTokenizer.tokenize(config.serveCommand)
        if let path = ServeCommandParser.modelPath(from: tokens) {
            selectedModelID = (path as NSString).lastPathComponent
        }
    }

}
