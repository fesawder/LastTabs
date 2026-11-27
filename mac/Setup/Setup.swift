import AppKit

struct SetupFiles {
    let home: URL
    let resources: URL
    private var files: FileManager { .default }
    var helper: URL { home.appendingPathComponent("Applications/LastTabs Helper.app") }
    var extensionFolder: URL { home.appendingPathComponent("Library/Application Support/LastTabs/LastTabs") }
    var registration: URL {
        home.appendingPathComponent("Library/Application Support/Google/Chrome/NativeMessagingHosts/local.lasttabs.helper.json")
    }

    enum ChromeState: Equatable {
        case installed([String])
        case absent
        case unknown
    }

    var hasHelperFiles: Bool {
        [helper, registration, extensionFolder].contains { files.fileExists(atPath: $0.path) }
    }

    var helperRegistered: Bool {
        let executable = helper.appendingPathComponent("Contents/MacOS/LastTabsHelper").path
        guard files.isExecutableFile(atPath: executable),
              let host = try? readJSON(registration),
              let template = try? readJSON(resources.appendingPathComponent("host.json"))
        else { return false }
        return host["path"] as? String == executable &&
            host["allowed_origins"] as? [String] == template["allowed_origins"] as? [String]
    }

    private func readJSON(_ url: URL) throws -> [String: Any] {
        guard let result = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }

    var chromeFolder: URL {
        registration.deletingLastPathComponent().deletingLastPathComponent()
    }

    func profileChoices() -> [(String, String)] {
        guard let local = try? readJSON(chromeFolder.appendingPathComponent("Local State")),
              let profile = local["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: [String: Any]] else { return [] }
        return cache.keys.sorted().compactMap { folder in
            guard folder == "Default" || folder.hasPrefix("Profile "), !folder.contains("/") else { return nil }
            let name = cache[folder]?["name"] as? String ?? folder
            return (folder, name)
        }
    }

    func chromeState(in selectedFolder: URL? = nil) -> ChromeState {
        let chrome = selectedFolder ?? chromeFolder
        guard let host = try? readJSON(resources.appendingPathComponent("host.json")),
              let origin = (host["allowed_origins"] as? [String])?.first,
              let id = URL(string: origin)?.host else { return .unknown }
        let profiles: [URL]
        do {
            profiles = try files.contentsOfDirectory(at: chrome, includingPropertiesForKeys: nil)
        } catch let error as NSError where error.code == NSFileReadNoSuchFileError && error.domain == NSCocoaErrorDomain {
            return .absent
        } catch {
            return .unknown
        }

        let localState = try? readJSON(chrome.appendingPathComponent("Local State"))
        let profileInfo = (localState?["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]]
        var unreadable = false
        var installed: [String] = []
        for profile in profiles {
            let name = profile.lastPathComponent
            guard name == "Default" || name.hasPrefix("Profile ") || profileInfo?[name] != nil else { continue }
            for filename in ["Preferences", "Secure Preferences"] {
                let prefs = profile.appendingPathComponent(filename)
                do {
                    let data = try readJSON(prefs)
                    let settings = (data["extensions"] as? [String: Any])?["settings"] as? [String: [String: Any]]
                    if settings?.contains(where: { key, entry in
                        guard let path = entry["path"] as? String, !path.isEmpty else { return false }
                        return key == id || (entry["manifest"] as? [String: Any])?["name"] as? String == "Last Tabs" ||
                            URL(fileURLWithPath: path).pathComponents.contains {
                                let name = $0.lowercased()
                                return name == "lasttabs" || name.hasPrefix("lasttabs-v") || name.hasPrefix("lasttabs ")
                            }
                    }) == true {
                        installed.append(profileInfo?[name]?["name"] as? String ?? name)
                        break
                    }
                } catch let error as NSError where error.code == NSFileReadNoSuchFileError && error.domain == NSCocoaErrorDomain {
                    continue
                } catch {
                    unreadable = true
                }
            }
        }
        if !installed.isEmpty { return .installed(installed.sorted()) }
        return unreadable ? .unknown : .absent
    }

    private func copy(_ source: URL, to target: URL) throws {
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staging = target.deletingLastPathComponent().appendingPathComponent(".lasttabs-" + UUID().uuidString)
        defer { try? files.removeItem(at: staging) }
        try files.copyItem(at: source, to: staging)
        if files.fileExists(atPath: target.path) {
            _ = try files.replaceItemAt(target, withItemAt: staging)
        } else {
            try files.moveItem(at: staging, to: target)
        }
    }

    func prepareExtension() throws {
        try copy(resources.appendingPathComponent("LastTabs"), to: extensionFolder)
    }

    func install() throws {
        let bundledHelper = resources.appendingPathComponent("LastTabs Helper.app")
        let executable = "Contents/MacOS/LastTabsHelper"
        let existing = try? Data(contentsOf: helper.appendingPathComponent(executable))
        let bundled = try Data(contentsOf: bundledHelper.appendingPathComponent(executable))
        // Preserve macOS permission for the already-installed, identical helper.
        let icon = "Contents/Resources/LastTabsHelper.icns"
        let bundledIcon = try Data(contentsOf: bundledHelper.appendingPathComponent(icon))
        let info = "Contents/Info.plist"
        let bundledInfo = try Data(contentsOf: bundledHelper.appendingPathComponent(info))
        if existing != bundled ||
            (try? Data(contentsOf: helper.appendingPathComponent(info))) != bundledInfo ||
            (try? Data(contentsOf: helper.appendingPathComponent(icon))) != bundledIcon {
            try copy(bundledHelper, to: helper)
        }
        LSRegisterURL(helper as CFURL, true)
        NSWorkspace.shared.noteFileSystemChanged(helper.path)
        try prepareExtension()

        let template = try Data(contentsOf: resources.appendingPathComponent("host.json"))
        guard var host = try JSONSerialization.jsonObject(with: template) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        host["path"] = helper.appendingPathComponent(executable).path
        try files.createDirectory(at: registration.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: host).write(to: registration, options: .atomic)
    }

    func resetHelperPermission() -> Bool {
        // Register the bundled copy so macOS can resolve the identifier after an earlier uninstall.
        if !files.fileExists(atPath: helper.path) {
            LSRegisterURL(resources.appendingPathComponent("LastTabs Helper.app") as CFURL, false)
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        task.arguments = ["reset", "Accessibility", "local.lasttabs.helper"]
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0
        } catch { return false }
    }

    func uninstall() throws -> Int {
        let installed = [registration, helper, extensionFolder].filter { files.fileExists(atPath: $0.path) }
        for url in installed { try files.trashItem(at: url, resultingItemURL: nil) }
        let folder = extensionFolder.deletingLastPathComponent()
        if (try? files.contentsOfDirectory(atPath: folder.path).isEmpty) == true {
            try files.removeItem(at: folder)
        }
        return installed.count
    }
}

final class DraggableFile: NSImageView, NSDraggingSource {
    var file: URL? {
        didSet {
            image = file.flatMap { url in
                if url.pathExtension == "app", let preview = Bundle.main.url(forResource: "HelperPreview", withExtension: "png") {
                    return NSImage(contentsOf: preview)
                }
                return NSWorkspace.shared.icon(forFile: url.path)
            }
            setAccessibilityLabel(file?.lastPathComponent)
            isHidden = file == nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let file, let image else { return }
        let item = NSDraggingItem(pasteboardWriter: file as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

final class SetupApp: NSObject, NSApplicationDelegate {
    private let setup = SetupFiles(home: FileManager.default.homeDirectoryForCurrentUser, resources: Bundle.main.resourceURL!)
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 370, height: 340),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let status = NSTextField(wrappingLabelWithString: "Выбери, что нужно сделать.")
    private let extensionStatus = NSTextField(wrappingLabelWithString: "")
    private let helperStatus = NSTextField(wrappingLabelWithString: "")
    private lazy var installHelper = button("1. Установить помощник", #selector(install))
    private lazy var permission = button("2. Разрешить помощник в macOS", #selector(openPermission))
    private lazy var manageChrome = button("Открыть Chrome", #selector(chromeAction))
    private lazy var removeHelper = button("Удалить помощник и файлы…", #selector(remove))
    private lazy var checkChrome = button("Разрешить проверку статуса Chrome…", #selector(chooseChromeFolder))
    private var selectedChromeFolder: URL?
    private var refreshTimer: Timer?
    private let permissionsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "LastTabs"
        window.center()
        let title = heading
        title.font = .systemFont(ofSize: 24, weight: .semibold)
        let rows = [title, status, profilePicker, draggable, nextButton, removeHelper]
        profilePicker.isHidden = true
        draggable.isHidden = true
        draggable.imageScaling = .scaleProportionallyUpOrDown
        draggable.widthAnchor.constraint(equalToConstant: 56).isActive = true
        draggable.heightAnchor.constraint(equalToConstant: 56).isActive = true
        window.isMovableByWindowBackground = true
        status.stringValue = "Помощник для Mac определяет, когда ты отпускаешь Option. Сначала установим его, затем подключим Chrome."
        if setup.helperRegistered {
            nextButton.title = "Добавить LastTabs в профиль Chrome…"
            status.stringValue = "Помощник уже установлен. Выбери профиль, в котором нужен LastTabs."
        }
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        window.contentView = content
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        refresh()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidBecomeActive(_ notification: Notification) {
        refresh()
    }

    private let heading = NSTextField(labelWithString: "Настройка LastTabs")
    private let profilePicker = NSPopUpButton()
    private let draggable = DraggableFile()
    private var step = 0
    private lazy var nextButton = button("1 из 3 · Установить помощник", #selector(advance))

    private func refresh() {
        removeHelper.title = removal == nil ? "Удалить LastTabs…" : "Выйти из мастера удаления"
    }

    @objc private func advance() {
        if let removal { advanceRemoval(removal); return }
        switch step {
        case 0:
            let registered = setup.helperRegistered
            do { try setup.install() } catch { status.stringValue = error.localizedDescription; return }
            if registered { showChromeStep(); return }
            heading.stringValue = "2 из 3 · Разрешение macOS"
            status.stringValue = "Помощник установлен. В настройках включи LastTabs Helper. Если его нет в списке, перетащи туда иконку из этого окна."
            draggable.file = setup.helper
            nextButton.title = "Открыть настройки macOS"
            step = 1
        case 1:
            pinBesideDestination()
            guard NSWorkspace.shared.open(permissionsURL) else {
                status.stringValue = "Открой «Конфиденциальность и безопасность» в настройках macOS и выбери «Управление устройством и доступ к данным»."
                return
            }
            nextButton.title = "Разрешение включено → Далее"
            step = 2
        case 2:
            showChromeStep()
        case 3:
            pinBesideDestination()
            guard openChosenProfile() else { return }
            profilePicker.isHidden = true
            nextButton.title = "Вижу Last Tabs в Chrome → Далее"
            step = 4
        case 4:
            finishWizard()
        default:
            NSApp.terminate(nil)
        }
        refresh()
    }

    private func showChromeStep() {
        heading.stringValue = "Расширение Chrome"
        profilePicker.removeAllItems()
        for (folder, name) in setup.profileChoices() {
            profilePicker.addItem(withTitle: name + " (" + folder + ")")
            profilePicker.lastItem?.representedObject = folder
        }
        profilePicker.isHidden = profilePicker.numberOfItems == 0
        let instruction = profilePicker.isHidden ? "Выбери нужный профиль в Chrome." : "Выбери профиль ниже."
        status.stringValue = instruction + " На странице расширений включи режим разработчика и перетащи туда папку из этого окна."
        draggable.file = setup.extensionFolder
        nextButton.title = "Открыть расширения Chrome"
        step = 3
    }

    private func openChosenProfile() -> Bool {
        guard let folder = profilePicker.selectedItem?.representedObject as? String else {
            openChrome()
            return true
        }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome"),
              let executable = Bundle(url: app)?.executableURL else {
            status.stringValue = "Google Chrome не найден."
            return false
        }
        let chrome = Process()
        chrome.executableURL = executable
        chrome.arguments = ["--profile-directory=" + folder, "chrome://extensions/"]
        do { try chrome.run(); return true }
        catch { status.stringValue = error.localizedDescription; return false }
    }

    private func pinBesideDestination() {
        if let screen = window.screen ?? NSScreen.main {
            let area = screen.visibleFrame
            window.setFrameTopLeftPoint(NSPoint(x: area.minX + 12, y: area.maxY - 20))
        }
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.level = .floating
    }

    private func finishWizard() {
        window.level = .normal
        draggable.file = nil
        heading.stringValue = "Готово"
        status.stringValue = "Открой две вкладки Chrome и нажми Option+Q."
        nextButton.title = "Закрыть"
        step = 5
    }

    @objc private func chooseChromeFolder() {
        let panel = NSOpenPanel()
        panel.title = "Проверка установки LastTabs"
        panel.message = "Выбери папку Chrome. Установщик проверит в настройках профилей, есть ли LastTabs."
        panel.prompt = "Проверить"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = setup.chromeFolder.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let folder = panel.url else { return }
            guard folder.lastPathComponent == "Chrome" else {
                self.status.stringValue = "Выбери папку Chrome внутри папки Google."
                return
            }
            self.selectedChromeFolder = folder
            self.refresh()
            self.status.stringValue = self.setup.chromeState(in: folder) == .unknown
                ? "macOS по-прежнему закрывает доступ к настройкам Chrome. Кнопка 3 откроет список расширений для ручной проверки."
                : "Проверка завершена. Результат указан в строке «Расширение Chrome»."
        }
    }

    @objc private func chromeAction() {
        switch setup.chromeState(in: selectedChromeFolder) {
        case .absent:
            addToChrome()
        case .installed:
            status.stringValue = "Чтобы удалить расширение, нажми «Удалить» на карточке Last Tabs в Chrome."
            openChrome()
        case .unknown:
            addToChrome(checkFirst: true)
        }
    }

    @objc private func openPermission() {
        status.stringValue = "Включи LastTabs Helper в разделе «Управление устройством и доступ к данным» (на старых версиях macOS — «Универсальный доступ»). Если его нет в списке, нажми «+», затем ⌘⇧G и введи ~/Applications."
        NSWorkspace.shared.open(permissionsURL)
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    @objc private func install() {
        do {
            try setup.install()
            refresh()
            status.stringValue = "Помощник установлен. Дальше нажми кнопку 2 и включи разрешение в macOS."
        } catch {
            status.stringValue = "Не удалось установить помощник. \(error.localizedDescription)"
        }
    }

    private func openChrome() {
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            status.stringValue = "Google Chrome не найден."
            return
        }
        NSWorkspace.shared.open([URL(string: "chrome://extensions/")!],
                                withApplicationAt: chrome, configuration: .init()) { _, error in
            if let error { DispatchQueue.main.async { self.status.stringValue = error.localizedDescription } }
        }
    }

    private func addToChrome(checkFirst: Bool = false) {
        if !FileManager.default.fileExists(atPath: setup.extensionFolder.path) {
            do {
                try setup.prepareExtension()
                refresh()
            } catch {
                status.stringValue = "Не удалось подготовить расширение. \(error.localizedDescription)"
                return
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(setup.extensionFolder.path, forType: .string)
        status.stringValue = """
        Путь скопирован. В Chrome включи «Режим разработчика» и нажми «Загрузить распакованное расширение». В окне выбора нажми ⌘⇧G, вставь путь, нажми Enter и подтверди выбор папки.
        """
        if checkFirst {
            status.stringValue = "Проверь, есть ли карточка Last Tabs в Chrome. Если её нет, путь к папке уже скопирован. " + status.stringValue
        }
        openChrome()
    }

    private enum Removal { case chrome, confirmChrome, files, permission, confirmPermission, done }
    private var removal: Removal?

    @objc private func remove() {
        profilePicker.isHidden = true
        if removal != nil {
            NSApp.terminate(nil)
            return
        }
        draggable.file = nil
        window.level = .normal
        if setup.chromeState() == .absent {
            showFileRemoval()
        } else {
            removal = .chrome
            heading.stringValue = "1 из 2 · Расширение Chrome"
            status.stringValue = "В каждом профиле с LastTabs нажми «Удалить» на карточке расширения. Это окно останется рядом."
            nextButton.title = "Открыть расширения Chrome"
        }
        refresh()
    }

    private func showFileRemoval() {
        removal = .files
        heading.stringValue = "2 из 2 · Помощник Mac"
        status.stringValue = "Мастер сбросит разрешение LastTabs Helper и переместит файлы установки в Корзину."
        nextButton.title = "Удалить помощник и сбросить доступ"
    }

    private func advanceRemoval(_ stage: Removal) {
        switch stage {
        case .chrome:
            pinBesideDestination()
            openChrome()
            removal = .confirmChrome
            nextButton.title = "Карточки Last Tabs больше нет → Далее"
        case .confirmChrome:
            showFileRemoval()
        case .files:
            let reset = setup.resetHelperPermission()
            do {
                _ = try setup.uninstall()
            } catch {
                status.stringValue = "Не удалось убрать все файлы. " + error.localizedDescription
                nextButton.title = "Повторить удаление"
                return
            }
            if reset { finishRemoval(); return }
            removal = .permission
            heading.stringValue = "Разрешение macOS"
            status.stringValue = "Файлы убраны. macOS не подтвердила сброс доступа. Если LastTabs Helper остался в списке, выбери его и нажми «−»."
            nextButton.title = "Открыть список разрешений"
        case .permission:
            pinBesideDestination()
            guard NSWorkspace.shared.open(permissionsURL) else { return }
            removal = .confirmPermission
            nextButton.title = "LastTabs Helper отсутствует → Готово"
        case .confirmPermission:
            finishRemoval()
        case .done:
            NSApp.terminate(nil)
        }
    }

    private func finishRemoval() {
        removal = .done
        window.level = .normal
        heading.stringValue = "Удаление завершено"
        status.stringValue = "Файлы помощника убраны. Настройка доступа завершена."
        nextButton.title = "Закрыть"
        removeHelper.isHidden = true
    }
}
