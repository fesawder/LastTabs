import AppKit

if CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--check-install" {
    let home = URL(fileURLWithPath: CommandLine.arguments[2])
    let setup = SetupFiles(home: home, resources: URL(fileURLWithPath: CommandLine.arguments[3]))
    precondition(!setup.helperRegistered && setup.chromeState() == .absent)
    try setup.install()
    try setup.install()
    precondition(setup.helperRegistered && setup.chromeState() == .absent)
    let profile = home.appendingPathComponent("Library/Application Support/Google/Chrome/Default")
    try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
    let preferences = profile.appendingPathComponent("Preferences")
    try Data(#"{"extensions":{"settings":{"legacy":{"path":"/old/LastTabs-v1.2/LastTabs"}}}}"#.utf8)
        .write(to: preferences)
    precondition(setup.chromeState() == .installed(["Default"]))
    try Data(#"{"extensions":{"settings":{"gmblbmpmjjngelbblmjjfjiolhcigkia":{"state":2}}}}"#.utf8)
        .write(to: preferences)
    precondition(setup.chromeState() == .absent)
    try Data("corrupt".utf8).write(to: preferences)
    precondition(setup.chromeState() == .unknown)
    print("Chrome detection: absent, legacy install, removed entry and unreadable preferences passed.")
    exit(0)
}

let app = NSApplication.shared
let delegate = SetupApp()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
