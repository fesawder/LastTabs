import AppKit
import CoreGraphics
import Carbon.HIToolbox

private final class LastTabsHelper {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?
    private var cycling = false
    private var consumedQ = false
    private var lastStatus = ""

    private func send(_ type: String) {
        let payload = Data("{\"type\":\"\(type)\"}".utf8)
        var size = UInt32(payload.count)
        var message = withUnsafeBytes(of: &size) { Data($0) }
        message.append(payload)
        do {
            try FileHandle.standardOutput.write(contentsOf: message)
        } catch {
            exit(0)
        }
    }

    private func status(_ value: String) {
        guard value != lastStatus else { return }
        lastStatus = value
        send(value)
    }

    private var chromeFocused: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.google.Chrome"
    }

    private let shortcutEvent = Notification.Name("local.lasttabs.helper.shortcut")

    // Chrome starts one host per profile. Only the first tap receives the consumed
    // keystroke; relay its ordered commands to every host in the login session.
    private func relay(_ command: String) {
        DistributedNotificationCenter.default().postNotificationName(
            shortcutEvent, object: command, userInfo: nil, deliverImmediately: true)
    }

    private func finish() {
        guard cycling else { return }
        cycling = false
        relay("release")
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let unchanged = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            finish()
            consumedQ = false
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return unchanged
        }

        let optionDown = event.flags.contains(.maskAlternate)
        if !optionDown || !chromeFocused { finish() }
        guard type == .keyDown || type == .keyUp,
              event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_Q)
        else { return unchanged }

        if type == .keyUp {
            let swallow = consumedQ
            consumedQ = false
            return swallow ? nil : unchanged
        }
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return consumedQ ? nil : unchanged
        }

        let incompatible: CGEventFlags = [.maskCommand, .maskControl, .maskSecondaryFn]
        guard chromeFocused, optionDown, event.flags.intersection(incompatible).isEmpty
        else { return unchanged }

        consumedQ = true
        cycling = true
        relay(event.flags.contains(.maskShift) ? "previous" : "next")
        return nil
    }

    private func updateTap() {
        guard AXIsProcessTrusted() else {
            finish()
            if let tap { CFMachPortInvalidate(tap) }
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            tap = nil
            source = nil
            consumedQ = false
            status("permission")
            return
        }
        if let tap, CFMachPortIsValid(tap) {
            status("ready")
            return
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        let mask = [CGEventType.flagsChanged, .keyDown, .keyUp].reduce(CGEventMask(0)) {
            $0 | (CGEventMask(1) << $1.rawValue)
        }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            return Unmanaged<LastTabsHelper>.fromOpaque(context).takeUnretainedValue().receive(type, event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap, let newSource = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            status("unavailable")
            return
        }
        source = newSource
        CFRunLoopAddSource(CFRunLoopGetMain(), newSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        status("ready")
    }

    func run() {
        // Chrome sends no commands to the helper. Closing its pipe ends this process.
        DispatchQueue.global().async {
            while !FileHandle.standardInput.availableData.isEmpty {}
            exit(0)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier != "com.google.Chrome" { self?.finish() }
        }
        DistributedNotificationCenter.default().addObserver(forName: shortcutEvent, object: nil, queue: .main) { [weak self] note in
            guard let command = note.object as? String, ["next", "previous", "release"].contains(command) else { return }
            self?.send(command)
        }
        updateTap()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.updateTap()
        }
        CFRunLoopRun()
    }
}

// Chrome invokes the host with the extension origin as its first argument.
guard CommandLine.arguments.count > 1, CommandLine.arguments[1] == allowedOrigin else {
    exit(0)
}
LastTabsHelper().run()
