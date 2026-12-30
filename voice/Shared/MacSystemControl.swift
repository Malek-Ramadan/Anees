#if os(macOS)
import AppKit
import Carbon.HIToolbox
import CoreAudio
import CoreBluetooth
import CoreWLAN
import Darwin
import Foundation
import IOBluetooth
import IOKit.ps

// MARK: - Safety Classification

enum SystemControlSafety: Equatable, Sendable {
    case allow
    case requireConfirmation(reason: String)
    case blocked(reason: String)
}

// MARK: - Live System Snapshot

struct MacSystemSnapshot: Equatable, Sendable {
    let brightnessPct: Int?
    let volumePct: Int?
    let isMuted: Bool?
    let darkMode: Bool?
    let wifiPowered: Bool?
    let wifiSSID: String?
    let bluetoothPowered: Bool?
    let batteryPct: Int?
    let isCharging: Bool?
    let lowPowerMode: Bool
    let displayCount: Int
    let activeInputSource: String?
    let openApps: [String]

    func promptLine(maxChars: Int = 320) -> String {
        var parts: [String] = []
        if let b = brightnessPct { parts.append("brightness=\(b)%") }
        if let v = volumePct {
            let muteTag = (isMuted == true) ? " (muted)" : ""
            parts.append("vol=\(v)%\(muteTag)")
        } else if isMuted == true {
            parts.append("audio=muted")
        }
        if let dm = darkMode { parts.append("theme=\(dm ? "dark" : "light")") }
        if let wp = wifiPowered {
            if wp, let ssid = wifiSSID, !ssid.isEmpty {
                parts.append("wifi=\(ssid)")
            } else {
                parts.append("wifi=\(wp ? "on" : "off")")
            }
        }
        if let bp = bluetoothPowered { parts.append("bt=\(bp ? "on" : "off")") }
        if let bat = batteryPct {
            let chg = (isCharging == true) ? "+" : ""
            let lpm = lowPowerMode ? ",LPM" : ""
            parts.append("bat=\(bat)%\(chg)\(lpm)")
        }
        parts.append("displays=\(displayCount)")
        if let kb = activeInputSource, !kb.isEmpty { parts.append("kb=\(kb)") }
        if !openApps.isEmpty {
            parts.append("apps=\(openApps.prefix(8).joined(separator: ","))")
        }
        let joined = parts.joined(separator: " | ")
        return String(joined.prefix(maxChars))
    }
}

// MARK: - Native macOS System Controller

@MainActor
enum MacSystemController {
    private static var caffeinateProcess: Process?

    private struct SystemError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    // MARK: Safety Classification

    nonisolated static func safetyClassification(category: String,
                                                 operation: String,
                                                 target: String? = nil,
                                                 value: String? = nil) -> SystemControlSafety {
        let cat = category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let op = operation.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let val = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tgt = (target ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let combined = "\(cat) \(op) \(tgt) \(val)"

        // Hard-blocked destructive OS actions
        let hardBlockedTerms = [
            "erase", "factory_reset", "factory reset", "reset_mac", "format_disk",
            "format disk", "disable_sip", "csrutil", "rm -rf", "wipe"
        ]
        if hardBlockedTerms.contains(where: { combined.contains($0) }) {
            return .blocked(reason: "Erasing, resetting, or formatting macOS is permanently blocked for safety.")
        }

        // High-impact / disruptive / security-sensitive operations always require confirmation
        if cat == "power" && ["restart", "reboot", "shutdown", "shut_down", "power_off", "logout", "log_out", "sleep", "sleep_mac"].contains(op) {
            return .requireConfirmation(reason: "Power action “\(op)” will interrupt active sessions or unsaved work.")
        }
        if cat == "security" || cat == "privacy" || cat == "firewall" || cat == "filevault" {
            return .requireConfirmation(reason: "Security or privacy change (\(cat): \(op)) requires explicit confirmation.")
        }
        if cat == "sharing" && ["on", "enable", "enabled", "true", "start"].contains(val.isEmpty ? op : val) {
            return .requireConfirmation(reason: "Enabling macOS Sharing (\(op)) exposes this Mac over the network.")
        }
        if cat == "finder" && op == "empty_trash" {
            return .requireConfirmation(reason: "Emptying the Trash permanently deletes files.")
        }
        if cat == "software_update" && ["install", "update", "upgrade"].contains(op) {
            return .requireConfirmation(reason: "Installing macOS software updates may restart your Mac.")
        }
        if cat == "printers" && ["cancel", "cancel_all", "cancel_jobs"].contains(op) {
            return .requireConfirmation(reason: "Cancelling active print jobs requires confirmation.")
        }
        if cat == "wifi" && ["off", "disable"].contains(val.isEmpty ? op : val) {
            return .requireConfirmation(reason: "Turning off Wi-Fi will disconnect this Mac from the network.")
        }
        return .allow
    }

    // MARK: Session Cleanup

    static func stopKeepAwake() {
        if let proc = caffeinateProcess, proc.isRunning {
            proc.terminate()
        }
        caffeinateProcess = nil
    }

    // MARK: Live System Snapshot

    static func captureSnapshot(display: CGDirectDisplayID = CGMainDisplayID()) -> MacSystemSnapshot {
        let brightness = readDisplayBrightness(display: display).map { Int(($0 * 100.0).rounded()) }
        let audio = readOutputAudioState()
        let dark = readDarkMode()
        let wifi = readWiFiState()
        let bt = readBluetoothPowered()
        let battery = readBatteryState()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications
            .filter { !$0.isTerminated && $0.activationPolicy == .regular && $0.processIdentifier != ownPID }
            .compactMap(\.localizedName)
            .filter { !AgentStep.blockedAppNames.contains($0.lowercased()) }
        return MacSystemSnapshot(
            brightnessPct: brightness,
            volumePct: audio?.volume,
            isMuted: audio?.muted,
            darkMode: dark,
            wifiPowered: wifi?.powered,
            wifiSSID: wifi?.ssid,
            bluetoothPowered: bt,
            batteryPct: battery?.percent,
            isCharging: battery?.charging,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            displayCount: NSScreen.screens.count,
            activeInputSource: currentInputSourceName(),
            openApps: Array(NSOrderedSet(array: apps).compactMap { $0 as? String })
        )
    }

    // MARK: Execute System Query

    static func executeQuery(topic rawTopic: String, display: CGDirectDisplayID = CGMainDisplayID()) async throws -> String {
        let topic = rawTopic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch topic {
        case "brightness", "display", "displays", "screen":
            let count = NSScreen.screens.count
            let screensDesc = NSScreen.screens.enumerated().map { idx, scr in
                let sz = scr.frame.size
                return "Display \(idx + 1) (\(Int(sz.width))×\(Int(sz.height)))"
            }.joined(separator: ", ")
            if let b = readDisplayBrightness(display: display) {
                let pct = Int((b * 100.0).rounded())
                return "Screen brightness is \(pct)% (\(count) display\(count == 1 ? "" : "s"): \(screensDesc))."
            }
            return "\(count) display\(count == 1 ? "" : "s") connected: \(screensDesc)."

        case "volume", "sound", "audio", "output", "devices":
            let state = readOutputAudioState()
            let devices = listAudioDevices(isOutput: true)
            let defaultOut = defaultAudioDeviceName(isOutput: true)
            var parts: [String] = []
            if let state {
                parts.append("Volume is \(state.volume)%\(state.muted ? " (muted)" : "")")
            }
            if let defaultOut {
                parts.append("output: \(defaultOut)")
            }
            if !devices.isEmpty {
                parts.append("available outputs: \(devices.map(\.name).joined(separator: ", "))")
            }
            return parts.isEmpty ? "Couldn’t read audio status." : parts.joined(separator: "; ") + "."

        case "battery", "power":
            let lpm = ProcessInfo.processInfo.isLowPowerModeEnabled
            if let bat = readBatteryState() {
                let stateStr = bat.charging ? "charging" : (bat.pluggedIn ? "plugged in" : "on battery")
                let lpmStr = lpm ? ", Low Power Mode is on" : ""
                return "Battery is at \(bat.percent)% (\(stateStr)\(lpmStr))."
            }
            return "Running on AC power (no internal battery detected; Low Power Mode is \(lpm ? "on" : "off"))."

        case "wifi", "wi-fi", "network":
            if let wifi = readWiFiState() {
                if !wifi.powered { return "Wi-Fi is turned off." }
                if let ssid = wifi.ssid, !ssid.isEmpty {
                    let ip = activeIPAddress()
                    return ip.map { "Wi-Fi is on, connected to \(ssid) (IP \($0))." } ?? "Wi-Fi is on, connected to \(ssid)."
                }
                return "Wi-Fi is on, not connected to a network."
            }
            return "Couldn’t read Wi-Fi status."

        case "bluetooth":
            guard try await requestBluetoothAccess() else { return bluetoothAccessNeeded }
            if let on = readBluetoothPowered() {
                let connected = connectedBluetoothDeviceNames()
                if !on { return "Bluetooth is turned off." }
                if connected.isEmpty { return "Bluetooth is on (no devices currently connected)." }
                return "Bluetooth is on. Connected: \(connected.joined(separator: ", "))."
            }
            return "Couldn’t read Bluetooth status."

        case "storage", "disk":
            let home = FileManager.default.homeDirectoryForCurrentUser
            if let vals = try? home.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
               let total = vals.volumeTotalCapacity,
               let avail = vals.volumeAvailableCapacityForImportantUsage {
                let fmt = ByteCountFormatter()
                fmt.countStyle = .decimal
                return "Storage: \(fmt.string(fromByteCount: avail)) available of \(fmt.string(fromByteCount: Int64(total)))."
            }
            return "Couldn’t read storage information."

        case "appearance", "theme", "dark_mode":
            if let dm = readDarkMode() {
                return "Appearance is currently set to \(dm ? "Dark" : "Light") Mode."
            }
            return "Couldn’t read appearance mode."

        case "windows", "apps", "open_windows":
            let snap = captureSnapshot(display: display)
            if snap.openApps.isEmpty { return "No other user applications are currently open." }
            return "Open apps (\(snap.openApps.count)): \(snap.openApps.joined(separator: ", "))."

        case "keyboard", "input_source", "language":
            let cur = currentInputSourceName() ?? "Unknown"
            let all = availableInputSourceNames()
            return "Active keyboard layout: \(cur) (enabled: \(all.joined(separator: ", ")))."

        case "printers", "printer":
            let out = runProcess("/usr/bin/lpstat", args: ["-p", "-d"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return out.isEmpty ? "No printers are currently configured." : out

        case "time_machine", "backup":
            let out = runProcess("/usr/bin/tmutil", args: ["status"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let last = runProcess("/usr/bin/tmutil", args: ["latestbackup"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let running = out.contains("Running = 1")
            if !last.isEmpty {
                return "Time Machine is \(running ? "currently backing up" : "idle"). Latest backup: \(last)."
            }
            return "Time Machine is \(running ? "running" : "idle") (no local backup snapshot reported)."

        case "spotlight":
            let out = runProcess("/usr/bin/mdutil", args: ["-s", "/"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return out.isEmpty ? "Couldn’t read Spotlight indexing status." : out

        case "about", "mac", "system", "specs":
            let os = ProcessInfo.processInfo.operatingSystemVersionString
            let ramGB = Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0).rounded())
            let cores = ProcessInfo.processInfo.processorCount
            return "macOS \(os), \(ramGB) GB RAM, \(cores) CPU cores."

        default:
            let snap = captureSnapshot(display: display)
            return "System status: \(snap.promptLine(maxChars: 420))."
        }
    }

    // MARK: Execute System Control

    static func executeControl(category rawCategory: String,
                               operation rawOperation: String,
                               target: String? = nil,
                               value: String? = nil,
                               display: CGDirectDisplayID = CGMainDisplayID()) async throws -> String {
        let category = rawCategory.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let operation = rawOperation.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let val = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tgt = target?.trimmingCharacters(in: .whitespacesAndNewlines)

        let safety = safetyClassification(category: category, operation: operation, target: tgt, value: val)
        if case .blocked(let reason) = safety {
            throw SystemError(reason)
        }

        switch category {
        case "brightness", "display", "screen":
            return try await handleDisplayControl(operation: operation, value: val, display: display)

        case "volume", "sound", "audio":
            return try handleAudioControl(operation: operation, target: tgt, value: val)

        case "media":
            return try handleMediaControl(operation: operation)

        case "appearance", "theme", "dark_mode":
            return try handleAppearanceControl(operation: operation, value: val)

        case "wifi", "wi-fi":
            return try handleWiFiControl(operation: operation, target: tgt, value: val)

        case "bluetooth":
            return try await handleBluetoothControl(operation: operation, target: tgt, value: val)

        case "network", "vpn":
            return try handleNetworkControl(operation: operation, target: tgt, value: val)

        case "airdrop":
            return try handleAirDropControl(operation: operation, value: val)

        case "focus", "dnd", "do_not_disturb":
            return try await handleFocusControl(operation: operation, target: tgt, value: val)

        case "power", "battery", "lock_screen", "screen_saver":
            return try await handlePowerControl(category: category, operation: operation, value: val)

        case "dock":
            return try handleDockControl(operation: operation, value: val)

        case "stage_manager", "desktop":
            return try handleDesktopControl(category: category, operation: operation, value: val)

        case "menubar", "menu_bar", "control_center":
            return try handleMenuBarControl(operation: operation, value: val)

        case "finder":
            return try handleFinderControl(operation: operation, value: val)

        case "keyboard", "input_source":
            return try handleKeyboardControl(operation: operation, target: tgt, value: val)

        case "trackpad", "mouse":
            return try handleTrackpadControl(operation: operation, value: val)

        case "accessibility":
            return try await handleAccessibilityControl(operation: operation, value: val)

        case "printers", "printer":
            return try handlePrinterControl(operation: operation, target: tgt)

        case "time_machine", "backup":
            return try handleTimeMachineControl(operation: operation)

        default:
            // Graceful handoff to System Settings Navigator if category matches a known pane.
            if let pane = MacSystemSettingsCatalog.resolve(category) ?? MacSystemSettingsCatalog.resolve(operation) {
                return try await MacSystemSettingsNavigator.openAndNavigate(
                    pane: pane.id,
                    targetApp: tgt,
                    settingQuery: operation,
                    desiredState: val,
                    autoClose: false
                )
            }
            throw SystemError("Unsupported system control category “\(category)”.")
        }
    }

    // MARK: - Display & Brightness Implementation

    private typealias DisplayServicesGetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias DisplayServicesSetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CoreDisplayGetUserBrightnessFn = @convention(c) (CGDirectDisplayID) -> Double
    private typealias CoreDisplaySetUserBrightnessFn = @convention(c) (CGDirectDisplayID, Double) -> Void

    private static var displayServicesHandle: UnsafeMutableRawPointer? = {
        dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    }()

    private static var coreDisplayHandle: UnsafeMutableRawPointer? = {
        dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY)
    }()

    static func readDisplayBrightness(display: CGDirectDisplayID = CGMainDisplayID()) -> Float? {
        if let handle = displayServicesHandle,
           let sym = dlsym(handle, "DisplayServicesGetBrightness") {
            let fn = unsafeBitCast(sym, to: DisplayServicesGetBrightnessFn.self)
            var val: Float = 0
            if fn(display, &val) == 0, val >= 0, val <= 1 {
                return val
            }
        }
        if let handle = coreDisplayHandle,
           let sym = dlsym(handle, "CoreDisplay_Display_GetUserBrightness") {
            let fn = unsafeBitCast(sym, to: CoreDisplayGetUserBrightnessFn.self)
            let v = fn(display)
            if v.isFinite, v >= 0, v <= 1 {
                return Float(v)
            }
        }
        return nil
    }

    @discardableResult
    private static func writeDisplayBrightness(_ value: Float, display: CGDirectDisplayID = CGMainDisplayID()) -> Bool {
        let clamped = max(0.0, min(1.0, value))
        if let handle = displayServicesHandle,
           let sym = dlsym(handle, "DisplayServicesSetBrightness") {
            let fn = unsafeBitCast(sym, to: DisplayServicesSetBrightnessFn.self)
            if fn(display, clamped) == 0 {
                return true
            }
        }
        if let handle = coreDisplayHandle,
           let sym = dlsym(handle, "CoreDisplay_Display_SetUserBrightness") {
            let fn = unsafeBitCast(sym, to: CoreDisplaySetUserBrightnessFn.self)
            fn(display, Double(clamped))
            return true
        }
        return false
    }

    private static func postHardwareAuxKey(_ keyType: Int32, repeats: Int = 1) {
        let count = max(1, min(16, repeats))
        for _ in 0..<count {
            let keyDownData = Int((Int32(keyType) << 16) | (0xa << 8))
            let keyUpData = Int((Int32(keyType) << 16) | (0xb << 8))
            if let down = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: 0xa00),
                                             timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: keyDownData, data2: -1)?.cgEvent,
               let up = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: 0xb00),
                                           timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: keyUpData, data2: -1)?.cgEvent {
                GlobalSafetyMonitor.shared.markSyntheticKeyboard()
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
        }
    }

    private static func handleDisplayControl(operation: String, value: String?, display: CGDirectDisplayID) async throws -> String {
        if operation == "night_shift" {
            return try await toggleNightShift(desired: value ?? operation)
        }
        if operation == "sleep" || operation == "display_sleep" || operation == "turn_off" {
            _ = runProcess("/usr/bin/pmset", args: ["displaysleepnow"])
            return "Put display to sleep."
        }
        if operation == "lock" || operation == "lock_screen" {
            return lockScreenNow()
        }
        if operation == "true_tone" || operation == "auto_brightness" || operation == "resolution" || operation == "mirror" {
            return try await MacSystemSettingsNavigator.openAndNavigate(
                pane: "displays",
                targetApp: nil,
                settingQuery: operation.replacingOccurrences(of: "_", with: " "),
                desiredState: value,
                autoClose: false
            )
        }

        // Brightness adjustment
        let stepDelta: Float = parsePercentageDelta(value) ?? 0.125 // ~2 macOS brightness notches
        let current = readDisplayBrightness(display: display)

        var targetLevel: Float?
        if let pct = parseAbsolutePercentage(value), ["set", "brightness", "level", ""].contains(operation) {
            targetLevel = pct
        } else {
            switch operation {
            case "increase", "up", "raise", "brighter", "higher":
                if let cur = current {
                    targetLevel = min(1.0, cur + stepDelta)
                } else {
                    postHardwareAuxKey(2 /* NX_KEYTYPE_BRIGHTNESS_UP */, repeats: max(1, Int((stepDelta / 0.0625).rounded())))
                    return "Increased screen brightness."
                }
            case "decrease", "down", "lower", "dim", "dimmer":
                if let cur = current {
                    targetLevel = max(0.05, cur - stepDelta)
                } else {
                    postHardwareAuxKey(3 /* NX_KEYTYPE_BRIGHTNESS_DOWN */, repeats: max(1, Int((stepDelta / 0.0625).rounded())))
                    return "Decreased screen brightness."
                }
            case "max", "maximum", "full":
                targetLevel = 1.0
            case "min", "minimum", "lowest":
                targetLevel = 0.06
            default:
                if let pct = parseAbsolutePercentage(value ?? operation) {
                    targetLevel = pct
                }
            }
        }

        guard let desired = targetLevel else {
            throw SystemError("Specify a brightness action (increase, decrease, or percentage 0–100%).")
        }
        if writeDisplayBrightness(desired, display: display) {
            let verified = readDisplayBrightness(display: display) ?? desired
            let pct = Int((verified * 100.0).rounded())
            return "Screen brightness set to \(pct)%."
        }
        // Fallback for external monitors that ignore DisplayServices
        let key: Int32 = (desired >= (current ?? 0.5)) ? 2 : 3
        postHardwareAuxKey(key, repeats: 2)
        return "Adjusted screen brightness via hardware brightness keys."
    }

    private static func toggleNightShift(desired: String) async throws -> String {
        // Attempt CoreBrightness CBBlueLightClient dynamically; fall back to System Settings → Displays.
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        if let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type {
            let client = cls.init()
            let setSel = NSSelectorFromString("setEnabled:")
            if client.responds(to: setSel) {
                let d = desired.lowercased()
                let enable: Bool
                if ["off", "disable", "false", "0"].contains(d) {
                    enable = false
                } else {
                    enable = true
                }
                typealias SetEnabledIMP = @convention(c) (AnyObject, Selector, Bool) -> Bool
                let imp = client.method(for: setSel)
                let fn = unsafeBitCast(imp, to: SetEnabledIMP.self)
                if fn(client, setSel, enable) {
                    return "Turned Night Shift \(enable ? "on" : "off")."
                }
            }
        }
        return try await MacSystemSettingsNavigator.openAndNavigate(
            pane: "displays",
            targetApp: nil,
            settingQuery: "Night Shift",
            desiredState: desired,
            autoClose: false
        )
    }

    // MARK: - Audio & Media Implementation

    private struct AudioDeviceInfo {
        let id: AudioDeviceID
        let name: String
    }

    private static func listAudioDevices(isOutput: Bool) -> [AudioDeviceInfo] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
            return []
        }
        let scope: AudioObjectPropertyScope = isOutput ? kAudioDevicePropertyScopeOutput : kAudioDevicePropertyScopeInput
        var result: [AudioDeviceInfo] = []
        for id in ids {
            var streamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: scope,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streamAddr, 0, nil, &streamSize) == noErr,
                  streamSize > 0 else { continue }
            if let name = audioDeviceName(id: id) {
                result.append(AudioDeviceInfo(id: id, name: name))
            }
        }
        return result
    }

    private static func audioDeviceName(id: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &cfName) == noErr,
              let name = cfName?.takeRetainedValue() as String? else { return nil }
        return name
    }

    private static func defaultAudioDeviceName(isOutput: Bool) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: isOutput ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr else {
            return nil
        }
        return audioDeviceName(id: deviceID)
    }

    private static func setDefaultAudioDevice(id: AudioDeviceID, isOutput: Bool) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: isOutput ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutableID = id
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &mutableID) == noErr
    }

    private static func readOutputAudioState() -> (volume: Int, muted: Bool)? {
        let res = runAppleScript("set s to get volume settings\nreturn ((output volume of s) as string) & \",\" & ((output muted of s) as string)")
        guard res.ok else { return nil }
        let parts = res.output.split(separator: ",")
        guard parts.count == 2, let vol = Int(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let muted = parts[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
        return (vol, muted)
    }

    private static func handleAudioControl(operation: String, target: String?, value: String?) throws -> String {
        if operation == "switch_output" || operation == "output_device" || operation == "switch_input" || operation == "input_device" {
            let isOutput = !operation.contains("input")
            guard let query = (target ?? value)?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
                let names = listAudioDevices(isOutput: isOutput).map(\.name)
                return "Available audio \(isOutput ? "output" : "input") devices: \(names.joined(separator: ", "))."
            }
            let devices = listAudioDevices(isOutput: isOutput)
            let qLower = query.lowercased()
            guard let match = devices.first(where: { $0.name.lowercased() == qLower })
                ?? devices.first(where: { $0.name.lowercased().contains(qLower) || qLower.contains($0.name.lowercased()) }) else {
                let names = devices.map(\.name).joined(separator: ", ")
                throw SystemError("Couldn’t find audio device “\(query)”. Available: \(names).")
            }
            guard setDefaultAudioDevice(id: match.id, isOutput: isOutput) else {
                throw SystemError("macOS rejected switching to audio device “\(match.name)”.")
            }
            return "Switched audio \(isOutput ? "output" : "input") to \(match.name)."
        }

        if operation == "mic_mute" || operation == "input_mute" {
            let mute = !["off", "unmute", "false"].contains((value ?? "").lowercased())
            let level = mute ? 0 : 75
            let res = runAppleScript("set volume input volume \(level)")
            guard res.ok else { throw SystemError("Couldn’t adjust microphone input volume.") }
            return mute ? "Muted microphone input (0%)." : "Unmuted microphone input (\(level)%)."
        }

        if operation == "mute" || operation == "unmute" || operation == "toggle_mute" {
            let cur = readOutputAudioState()
            let shouldMute: Bool
            if operation == "mute" { shouldMute = true }
            else if operation == "unmute" { shouldMute = false }
            else { shouldMute = !(cur?.muted ?? false) }
            let res = runAppleScript("set volume output muted \(shouldMute ? "true" : "false")")
            guard res.ok else { throw SystemError("Couldn’t change mute state.") }
            return shouldMute ? "Muted system audio." : "Unmuted system audio."
        }

        let curVol = readOutputAudioState()?.volume ?? 50
        let delta = Int(((parsePercentageDelta(value) ?? 0.12) * 100.0).rounded())
        var newVol: Int?
        if let absPct = parseAbsolutePercentage(value), ["set", "volume", ""].contains(operation) {
            newVol = Int((absPct * 100.0).rounded())
        } else {
            switch operation {
            case "increase", "up", "raise", "louder", "higher": newVol = min(100, curVol + delta)
            case "decrease", "down", "lower", "quieter", "softer": newVol = max(0, curVol - delta)
            case "max", "maximum", "full": newVol = 100
            case "min", "minimum": newVol = 5
            default:
                if let absPct = parseAbsolutePercentage(value ?? operation) {
                    newVol = Int((absPct * 100.0).rounded())
                }
            }
        }
        guard let targetVol = newVol else {
            throw SystemError("Specify a volume action (increase, decrease, mute, unmute, or 0–100%).")
        }
        let unmuteClause = targetVol > 0 ? "set volume output muted false\n" : ""
        let res = runAppleScript("\(unmuteClause)set volume output volume \(targetVol)")
        guard res.ok else { throw SystemError("Couldn’t set system volume.") }
        let verified = readOutputAudioState()?.volume ?? targetVol
        return "System volume set to \(verified)%."
    }

    private static func handleMediaControl(operation: String) throws -> String {
        switch operation {
        case "play", "pause", "play_pause", "toggle":
            postHardwareAuxKey(16 /* NX_KEYTYPE_PLAY */)
            return "Toggled media playback."
        case "next", "skip", "forward":
            postHardwareAuxKey(17 /* NX_KEYTYPE_NEXT */)
            return "Skipped to next track."
        case "previous", "prev", "back":
            postHardwareAuxKey(18 /* NX_KEYTYPE_PREVIOUS */)
            return "Went to previous track."
        default:
            throw SystemError("Unsupported media command “\(operation)”.")
        }
    }

    // MARK: - Appearance

    private static func readDarkMode() -> Bool? {
        let res = runAppleScript("tell application \"System Events\" to tell appearance preferences to return dark mode")
        guard res.ok else { return nil }
        return res.output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
    }

    private static func handleAppearanceControl(operation: String, value: String?) throws -> String {
        let token = (value ?? operation).lowercased()
        let script: String
        if ["dark", "on", "enable", "true"].contains(token) {
            script = "tell application \"System Events\" to tell appearance preferences to set dark mode to true"
        } else if ["light", "off", "disable", "false"].contains(token) {
            script = "tell application \"System Events\" to tell appearance preferences to set dark mode to false"
        } else {
            script = "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode"
        }
        let res = runAppleScript(script)
        guard res.ok else { throw SystemError("Couldn’t switch appearance mode. Allow Automation permission for System Events if prompted.") }
        let verified = readDarkMode()
        return "Appearance set to \(verified == true ? "Dark" : "Light") Mode."
    }

    // MARK: - Wi-Fi, Bluetooth, Network, AirDrop

    private static func readWiFiState() -> (powered: Bool, ssid: String?, device: String)? {
        guard let iface = CWWiFiClient.shared().interface() else { return nil }
        return (iface.powerOn(), iface.ssid(), iface.interfaceName ?? "en0")
    }

    private static func activeIPAddress() -> String? {
        guard let device = CWWiFiClient.shared().interface()?.interfaceName else { return nil }
        let res = runProcess("/usr/sbin/ipconfig", args: ["getifaddr", device])
        let ip = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return ip.isEmpty ? nil : ip
    }

    private static func handleWiFiControl(operation: String, target: String?, value: String?) throws -> String {
        let ifaceName = CWWiFiClient.shared().interface()?.interfaceName ?? "en0"
        let token = (value ?? operation).lowercased()
        if operation == "status" || operation == "query" {
            if let s = readWiFiState() {
                return s.powered ? "Wi-Fi is on (\(s.ssid ?? "not connected"))." : "Wi-Fi is off."
            }
            return "Couldn’t read Wi-Fi status."
        }
        let turnOn: Bool
        if ["on", "enable", "true"].contains(token) { turnOn = true }
        else if ["off", "disable", "false"].contains(token) { turnOn = false }
        else { turnOn = !(readWiFiState()?.powered ?? true) }
        let res = runProcess("/usr/sbin/networksetup", args: ["-setairportpower", ifaceName, turnOn ? "on" : "off"])
        guard res.exitCode == 0 else {
            throw SystemError("Couldn’t turn Wi-Fi \(turnOn ? "on" : "off"): \(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return "Turned Wi-Fi \(turnOn ? "on" : "off")."
    }

    private static let bluetoothAccessNeeded =
        "I need permission to check Bluetooth. Allow Anees in System Settings → Privacy & Security → Bluetooth."

    /// Asks macOS for Bluetooth access when needed, without blocking the main thread. IOBluetooth
    /// would block it until the person answers, and macOS ends an app that has no usage description.
    private static func requestBluetoothAccess() async throws -> Bool {
        guard Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil else { return false }
        if CBManager.authorization == .notDetermined {
            let manager = CBCentralManager(delegate: nil, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
            for _ in 0..<150 where CBManager.authorization == .notDetermined { try await Task.sleep(for: .milliseconds(200)) }
            withExtendedLifetime(manager) {}
        }
        return CBManager.authorization == .allowedAlways
    }

    /// Never prompts: returns nil until Bluetooth access has been granted.
    private static func readBluetoothPowered() -> Bool? {
        guard CBManager.authorization == .allowedAlways else { return nil }
        guard let host = IOBluetoothHostController.default() else { return nil }
        return host.powerState == kBluetoothHCIPowerStateON
    }

    private static func connectedBluetoothDeviceNames() -> [String] {
        guard CBManager.authorization == .allowedAlways else { return [] }
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return [] }
        return paired.filter { $0.isConnected() }.compactMap(\.name)
    }

    private static func handleBluetoothControl(operation: String, target: String?, value: String?) async throws -> String {
        let token = (value ?? operation).lowercased()
        if operation == "status" || operation == "query" {
            guard try await requestBluetoothAccess() else { return bluetoothAccessNeeded }
            let on = readBluetoothPowered() ?? false
            let connected = connectedBluetoothDeviceNames()
            return on ? "Bluetooth is on\(connected.isEmpty ? "" : " (\(connected.joined(separator: ", ")))")." : "Bluetooth is off."
        }
        // Check if `blueutil` is installed; otherwise use System Settings → Bluetooth AX navigator.
        let desiredOn: Bool
        if ["on", "enable", "true"].contains(token) { desiredOn = true }
        else if ["off", "disable", "false"].contains(token) { desiredOn = false }
        else {
            guard try await requestBluetoothAccess() else { throw SystemError(bluetoothAccessNeeded) }
            desiredOn = !(readBluetoothPowered() ?? false)
        }

        for path in ["/opt/homebrew/bin/blueutil", "/usr/local/bin/blueutil"] where FileManager.default.isExecutableFile(atPath: path) {
            let res = runProcess(path, args: ["--power", desiredOn ? "1" : "0"])
            if res.exitCode == 0 {
                return "Turned Bluetooth \(desiredOn ? "on" : "off")."
            }
        }
        return try await MacSystemSettingsNavigator.openAndNavigate(
            pane: "bluetooth",
            targetApp: target,
            settingQuery: "Bluetooth",
            desiredState: desiredOn ? "on" : "off",
            autoClose: false
        )
    }

    private static func handleNetworkControl(operation: String, target: String?, value: String?) throws -> String {
        if operation == "vpn_list" || (operation == "list" && (target ?? "").lowercased().contains("vpn")) {
            let out = runProcess("/usr/sbin/scutil", args: ["--nc", "list"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return out.isEmpty ? "No VPN services configured." : out
        }
        if (operation == "connect" || operation == "disconnect"), let vpnName = target ?? value, !vpnName.isEmpty {
            let verb = operation == "connect" ? "start" : "stop"
            let res = runProcess("/usr/sbin/scutil", args: ["--nc", verb, vpnName])
            guard res.exitCode == 0 else {
                throw SystemError("Couldn’t \(operation) VPN “\(vpnName)”: \(res.stderr)")
            }
            return "\(operation == "connect" ? "Connecting" : "Disconnecting") VPN “\(vpnName)”."
        }
        throw SystemError("Specify a network action (e.g., Wi-Fi on/off or VPN connect/disconnect).")
    }

    private static func handleAirDropControl(operation: String, value: String?) throws -> String {
        let token = (value ?? operation).lowercased()
        let mode: String
        if token.contains("every") || token == "all" { mode = "Everyone" }
        else if token.contains("contact") { mode = "Contacts Only" }
        else { mode = "Off" }
        _ = runProcess("/usr/bin/defaults", args: ["write", "com.apple.sharingd", "DiscoverableMode", "-string", mode])
        return "Set AirDrop discoverability to \(mode)."
    }

    // MARK: - Focus / Do Not Disturb

    private static func handleFocusControl(operation: String, target: String?, value: String?) async throws -> String {
        let modeName = (target?.isEmpty == false ? target! : "Do Not Disturb")
        let token = (value ?? operation).lowercased()
        let desiredState: String = ["off", "disable", "false"].contains(token) ? "off" :
            (["on", "enable", "true"].contains(token) ? "on" : "toggle")
        return try await MacSystemSettingsNavigator.openAndNavigate(
            pane: "focus",
            targetApp: modeName,
            settingQuery: modeName,
            desiredState: desiredState,
            autoClose: false
        )
    }

    // MARK: - Power & Lock Screen

    private static func lockScreenNow() -> String {
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let sym = dlsym(handle, "SACLockScreenImmediate") {
            typealias LockFn = @convention(c) () -> Void
            let fn = unsafeBitCast(sym, to: LockFn.self)
            fn()
            return "Locked the screen."
        }
        let res = runAppleScript("tell application \"System Events\" to keystroke \"q\" using {command down, control down}")
        return res.ok ? "Locked the screen." : "Opened lock screen shortcut."
    }

    private static func handlePowerControl(category: String, operation: String, value: String?) async throws -> String {
        if category == "lock_screen" || operation == "lock" || operation == "lock_screen" {
            return lockScreenNow()
        }
        if category == "screen_saver" || operation == "start_screen_saver" || operation == "screen_saver" {
            _ = runProcess("/usr/bin/open", args: ["-a", "ScreenSaverEngine"])
            return "Started the screen saver."
        }
        if operation == "display_sleep" || operation == "sleep_display" {
            _ = runProcess("/usr/bin/pmset", args: ["displaysleepnow"])
            return "Put the display to sleep."
        }
        if operation == "keep_awake" || operation == "caffeinate" || operation == "prevent_sleep" {
            let token = (value ?? "on").lowercased()
            let enable = !["off", "disable", "stop", "false"].contains(token)
            if enable {
                if caffeinateProcess?.isRunning == true {
                    return "Keep-awake mode is already active."
                }
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
                proc.arguments = ["-di"]
                try proc.run()
                caffeinateProcess = proc
                return "Keep-awake enabled (display and system sleep paused until stopped or Voice ends)."
            } else {
                stopKeepAwake()
                return "Keep-awake disabled; normal sleep timers restored."
            }
        }
        if operation == "low_power_mode" {
            return try await MacSystemSettingsNavigator.openAndNavigate(
                pane: "battery",
                targetApp: nil,
                settingQuery: "Low Power Mode",
                desiredState: value,
                autoClose: false
            )
        }
        if operation == "sleep" || operation == "sleep_mac" {
            let res = runAppleScript("tell application \"System Events\" to sleep")
            guard res.ok else { throw SystemError("Couldn’t put Mac to sleep.") }
            return "Putting Mac to sleep."
        }
        if operation == "restart" || operation == "reboot" {
            let res = runAppleScript("tell application \"System Events\" to restart")
            guard res.ok else { throw SystemError("Couldn’t initiate restart.") }
            return "Initiating Mac restart."
        }
        if operation == "shutdown" || operation == "shut_down" || operation == "power_off" {
            let res = runAppleScript("tell application \"System Events\" to shut down")
            guard res.ok else { throw SystemError("Couldn’t initiate shutdown.") }
            return "Initiating Mac shutdown."
        }
        if operation == "logout" || operation == "log_out" {
            let res = runAppleScript("tell application \"System Events\" to log out")
            guard res.ok else { throw SystemError("Couldn’t initiate log out.") }
            return "Initiating log out."
        }
        throw SystemError("Unsupported power operation “\(operation)”.")
    }

    // MARK: - Dock, Desktop, Stage Manager, Menu Bar, Finder

    private static func handleDockControl(operation: String, value: String?) throws -> String {
        let token = (value ?? "").lowercased()
        switch operation {
        case "autohide", "auto_hide", "hide":
            let cur = readDefaultsBool(domain: "com.apple.dock", key: "autohide") ?? false
            let next = resolveBool(token: token, current: cur)
            _ = runProcess("/usr/bin/defaults", args: ["write", "com.apple.dock", "autohide", "-bool", next ? "true" : "false"])
            _ = runProcess("/usr/bin/killall", args: ["Dock"])
            return "Dock auto-hide turned \(next ? "on" : "off")."
        case "position", "orientation":
            let pos = ["left", "right", "bottom"].contains(token) ? token : "bottom"
            _ = runProcess("/usr/bin/defaults", args: ["write", "com.apple.dock", "orientation", "-string", pos])
            _ = runProcess("/usr/bin/killall", args: ["Dock"])
            return "Moved Dock to the \(pos)."
        case "magnification":
            let cur = readDefaultsBool(domain: "com.apple.dock", key: "magnification") ?? false
            let next = resolveBool(token: token, current: cur)
            _ = runProcess("/usr/bin/defaults", args: ["write", "com.apple.dock", "magnification", "-bool", next ? "true" : "false"])
            _ = runProcess("/usr/bin/killall", args: ["Dock"])
            return "Dock magnification turned \(next ? "on" : "off")."
        case "size", "tilesize":
            let px: Int
            if let explicit = Int(token.filter(\.isNumber)), (16...128).contains(explicit) {
                px = explicit
            } else if token.contains("small") { px = 36 }
            else if token.contains("large") || token.contains("big") { px = 76 }
            else { px = 52 }
            _ = runProcess("/usr/bin/defaults", args: ["write", "com.apple.dock", "tilesize", "-int", "\(px)"])
            _ = runProcess("/usr/bin/killall", args: ["Dock"])
            return "Set Dock icon size to \(px) px."
        case "minimize_effect":
            let eff = token.contains("scale") ? "scale" : "genie"
            _ = runProcess("/usr/bin/defaults", args: ["write", "com.apple.dock", "mineffect", "-string", eff])
            _ = runProcess("/usr/bin/killall", args: ["Dock"])
            return "Set Dock minimize effect to \(eff)."
        case "show_recents", "recents":
            let cur = readDefaultsBool(domain: "com.apple.dock", key: "show-recents") ?? true
            let next = resolveBool(token: token, current: cur)
            _ = runProcess("/usr/bin/defaults", args: ["write", "com.apple.dock", "show-recents", "-bool", next ? "true" : "false"])
            _ = runProcess("/usr/bin/killall", args: ["Dock"])
            return "Dock recent apps turned \(next ? "on" : "off")."
        default:
            throw SystemError("Unsupported Dock setting “\(operation)”.")
        }
    }

    private static func handleDesktopControl(category: String, operation: String, value: String?) throws -> String {
        let token = (value ?? operation).lowercased()
        if category == "stage_manager" || operation == "stage_manager" {
            let cur = readDefaultsBool(domain: "com.apple.WindowManager", key: "GloballyEnabled") ?? false
            let next = resolveBool(token: token, current: cur)
            _ = runProcess("/usr/bin/defaults", args: ["write", "com.apple.WindowManager", "GloballyEnabled", "-bool", next ? "true" : "false"])
            return "Turned Stage Manager \(next ? "on" : "off")."
        }
        throw SystemError("Unsupported desktop control “\(operation)”.")
    }

    private static func handleMenuBarControl(operation: String, value: String?) throws -> String {
        if operation == "autohide" || operation == "auto_hide" {
            let cur = readDefaultsBool(domain: "NSGlobalDomain", key: "_HIHideMenuBar") ?? false
            let next = resolveBool(token: (value ?? "").lowercased(), current: cur)
            let res = runAppleScript("tell application \"System Events\" to tell dock preferences to set autohide menu bar to \(next ? "true" : "false")")
            guard res.ok else { throw SystemError("Couldn’t toggle menu bar auto-hide.") }
            return "Menu bar auto-hide turned \(next ? "on" : "off")."
        }
        throw SystemError("Unsupported menu bar setting “\(operation)”.")
    }

    private static func handleFinderControl(operation: String, value: String?) throws -> String {
        let token = (value ?? "").lowercased()
        switch operation {
        case "hidden_files", "show_hidden_files":
            let cur = readDefaultsBool(domain: "com.apple.finder", key: "AppleShowAllFiles") ?? false
            let next = resolveBool(token: token, current: cur)
            _ = runProcess("/usr/bin/defaults", args: ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", next ? "true" : "false"])
            _ = runProcess("/usr/bin/killall", args: ["Finder"])
            return "\(next ? "Showing" : "Hiding") hidden files in Finder."
        case "file_extensions", "show_extensions":
            let cur = readDefaultsBool(domain: "NSGlobalDomain", key: "AppleShowAllExtensions") ?? false
            let next = resolveBool(token: token, current: cur)
            _ = runProcess("/usr/bin/defaults", args: ["write", "NSGlobalDomain", "AppleShowAllExtensions", "-bool", next ? "true" : "false"])
            _ = runProcess("/usr/bin/killall", args: ["Finder"])
            return "\(next ? "Showing" : "Hiding") all filename extensions in Finder."
        case "path_bar":
            let cur = readDefaultsBool(domain: "com.apple.finder", key: "ShowPathbar") ?? false
            let next = resolveBool(token: token, current: cur)
            _ = runProcess("/usr/bin/defaults", args: ["write", "com.apple.finder", "ShowPathbar", "-bool", next ? "true" : "false"])
            return "Finder path bar turned \(next ? "on" : "off")."
        case "status_bar":
            let cur = readDefaultsBool(domain: "com.apple.finder", key: "ShowStatusBar") ?? false
            let next = resolveBool(token: token, current: cur)
            _ = runProcess("/usr/bin/defaults", args: ["write", "com.apple.finder", "ShowStatusBar", "-bool", next ? "true" : "false"])
            return "Finder status bar turned \(next ? "on" : "off")."
        case "empty_trash":
            let res = runAppleScript("tell application \"Finder\" to empty trash")
            guard res.ok else { throw SystemError("Couldn’t empty Trash.") }
            return "Emptied the Trash."
        default:
            throw SystemError("Unsupported Finder setting “\(operation)”.")
        }
    }

    // MARK: - Keyboard, Input Sources, Trackpad & Accessibility

    private static func currentInputSourceName() -> String? {
        guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(src, kTISPropertyLocalizedName) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    private static func availableInputSourceNames() -> [String] {
        let filter: CFDictionary = [kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as Any] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else { return [] }
        return list.compactMap { src in
            guard let selectable = TISGetInputSourceProperty(src, kTISPropertyInputSourceIsSelectCapable),
                  CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(selectable).takeUnretainedValue()),
                  let raw = TISGetInputSourceProperty(src, kTISPropertyLocalizedName) else { return nil }
            return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
        }
    }

    private static func handleKeyboardControl(operation: String, target: String?, value: String?) throws -> String {
        if operation == "backlight" || operation == "keyboard_backlight" || operation == "brightness" {
            let token = (value ?? operation).lowercased()
            if ["up", "increase", "raise", "brighter"].contains(token) {
                postHardwareAuxKey(21 /* NX_KEYTYPE_ILLUMINATION_UP */, repeats: 3)
                return "Increased keyboard backlight brightness."
            }
            if ["down", "decrease", "lower", "dim"].contains(token) {
                postHardwareAuxKey(22 /* NX_KEYTYPE_ILLUMINATION_DOWN */, repeats: 3)
                return "Decreased keyboard backlight brightness."
            }
            if ["off", "0", "0%"].contains(token) {
                postHardwareAuxKey(22 /* NX_KEYTYPE_ILLUMINATION_DOWN */, repeats: 16)
                return "Turned off keyboard backlight."
            }
        }
        if operation == "input_source" || operation == "switch_language" || operation == "language" || operation == "layout" {
            let query = (target ?? value ?? "next").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let filter: CFDictionary = [kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as Any] as CFDictionary
            guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else {
                throw SystemError("Couldn’t read enabled keyboard input sources.")
            }
            let selectable: [(source: TISInputSource, name: String)] = list.compactMap { src in
                guard let cap = TISGetInputSourceProperty(src, kTISPropertyInputSourceIsSelectCapable),
                      CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(cap).takeUnretainedValue()),
                      let raw = TISGetInputSourceProperty(src, kTISPropertyLocalizedName) else { return nil }
                return (src, Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String)
            }
            guard !selectable.isEmpty else { throw SystemError("No selectable keyboard input sources found.") }
            if query == "next" || query == "switch" || query == "toggle" {
                let current = currentInputSourceName() ?? ""
                let idx = selectable.firstIndex(where: { $0.name == current }) ?? -1
                let next = selectable[(idx + 1) % selectable.count]
                guard TISSelectInputSource(next.source) == noErr else { throw SystemError("Couldn’t switch keyboard layout.") }
                return "Switched keyboard input to \(next.name)."
            }
            let aliases: [String: [String]] = [
                "english": ["abc", "u.s.", "us", "british", "english"],
                "arabic": ["arabic", "العربية"],
                "french": ["french", "français"],
                "german": ["german", "deutsch"],
                "spanish": ["spanish", "español"]
            ]
            let candidates = aliases[query] ?? [query]
            guard let match = selectable.first(where: { item in
                let low = item.name.lowercased()
                return candidates.contains(where: { low.contains($0) })
            }) else {
                throw SystemError("Keyboard input “\(query)” isn’t enabled. Enabled layouts: \(selectable.map(\.name).joined(separator: ", ")).")
            }
            guard TISSelectInputSource(match.source) == noErr else { throw SystemError("Couldn’t select \(match.name).") }
            return "Switched keyboard input to \(match.name)."
        }
        throw SystemError("Unsupported keyboard operation “\(operation)”.")
    }

    private static func handleTrackpadControl(operation: String, value: String?) throws -> String {
        let token = (value ?? "").lowercased()
        switch operation {
        case "natural_scrolling", "natural_scroll":
            let cur = readDefaultsBool(domain: "NSGlobalDomain", key: "com.apple.swipescrolldirection") ?? true
            let next = resolveBool(token: token, current: cur)
            _ = runProcess("/usr/bin/defaults", args: ["write", "NSGlobalDomain", "com.apple.swipescrolldirection", "-bool", next ? "true" : "false"])
            return "Natural Scrolling set to \(next ? "on" : "off") (some apps refresh on next scroll)."
        case "tap_to_click":
            let cur = readDefaultsBool(domain: "com.apple.AppleMultitouchTrackpad", key: "Clicking") ?? false
            let next = resolveBool(token: token, current: cur)
            _ = runProcess("/usr/bin/defaults", args: ["write", "com.apple.AppleMultitouchTrackpad", "Clicking", "-bool", next ? "true" : "false"])
            _ = runProcess("/usr/bin/defaults", args: ["write", "com.apple.driver.AppleBluetoothMultitouch.trackpad", "Clicking", "-bool", next ? "true" : "false"])
            return "Trackpad Tap to Click turned \(next ? "on" : "off")."
        default:
            throw SystemError("Unsupported trackpad setting “\(operation)”.")
        }
    }

    private static func handleAccessibilityControl(operation: String, value: String?) async throws -> String {
        let query = operation.replacingOccurrences(of: "_", with: " ")
        let pane: String
        if ["reduce_motion", "reduce_transparency", "increase_contrast", "invert_colors", "color_filters"].contains(operation) {
            pane = "accessibility_display"
        } else if ["mono_audio", "flash_screen"].contains(operation) {
            pane = "accessibility_audio"
        } else {
            pane = "accessibility"
        }
        return try await MacSystemSettingsNavigator.openAndNavigate(
            pane: pane,
            targetApp: nil,
            settingQuery: query,
            desiredState: value,
            autoClose: false
        )
    }

    private static func handlePrinterControl(operation: String, target: String?) throws -> String {
        switch operation {
        case "list", "status":
            let out = runProcess("/usr/bin/lpstat", args: ["-p", "-d"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return out.isEmpty ? "No printers configured." : out
        case "set_default":
            guard let name = target, !name.isEmpty else { throw SystemError("Specify a printer name.") }
            let res = runProcess("/usr/bin/lpoptions", args: ["-d", name])
            guard res.exitCode == 0 else { throw SystemError("Couldn’t set default printer “\(name)”.") }
            return "Set default printer to \(name)."
        case "cancel", "cancel_all", "cancel_jobs":
            let res = runProcess("/usr/bin/cancel", args: ["-a"])
            guard res.exitCode == 0 else { throw SystemError("Couldn’t cancel print jobs.") }
            return "Cancelled all queued print jobs."
        default:
            throw SystemError("Unsupported printer action “\(operation)”.")
        }
    }

    private static func handleTimeMachineControl(operation: String) throws -> String {
        switch operation {
        case "start", "backup":
            let res = runProcess("/usr/bin/tmutil", args: ["startbackup"])
            guard res.exitCode == 0 else { throw SystemError("Couldn’t start Time Machine backup: \(res.stderr)") }
            return "Started Time Machine backup."
        case "stop", "cancel":
            let res = runProcess("/usr/bin/tmutil", args: ["stopbackup"])
            guard res.exitCode == 0 else { throw SystemError("Couldn’t stop Time Machine backup.") }
            return "Stopped Time Machine backup."
        default:
            let out = runProcess("/usr/bin/tmutil", args: ["status"]).stdout
            return out.contains("Running = 1") ? "Time Machine backup is running." : "Time Machine is idle."
        }
    }

    // MARK: - Battery Reader & Helpers

    private static func readBatteryState() -> (percent: Int, charging: Bool, pluggedIn: Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for item in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, item)?.takeUnretainedValue() as? [String: Any],
                  let type = desc[kIOPSTypeKey] as? String, type == kIOPSInternalBatteryType,
                  let cur = desc[kIOPSCurrentCapacityKey] as? Int,
                  let maxCap = desc[kIOPSMaxCapacityKey] as? Int, maxCap > 0 else { continue }
            let pct = Int((Double(cur) / Double(maxCap) * 100.0).rounded())
            let charging = (desc[kIOPSIsChargingKey] as? Bool) ?? false
            let source = (desc[kIOPSPowerSourceStateKey] as? String) ?? ""
            return (pct, charging, source == kIOPSACPowerValue)
        }
        return nil
    }

    private static func readDefaultsBool(domain: String, key: String) -> Bool? {
        let res = runProcess("/usr/bin/defaults", args: ["read", domain, key])
        guard res.exitCode == 0 else { return nil }
        let out = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if out == "1" || out == "true" || out == "yes" { return true }
        if out == "0" || out == "false" || out == "no" { return false }
        return nil
    }

    private static func resolveBool(token: String, current: Bool) -> Bool {
        if ["on", "enable", "enabled", "true", "show", "yes"].contains(token) { return true }
        if ["off", "disable", "disabled", "false", "hide", "no"].contains(token) { return false }
        return !current
    }

    nonisolated static func parseAbsolutePercentage(_ raw: String?) -> Float? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: #"(?:^|\b)(\d{1,3})\s*%?(?:\b|$)"#),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let range = Range(match.range(at: 1), in: trimmed),
              let n = Int(trimmed[range]), (0...100).contains(n) else { return nil }
        return Float(n) / 100.0
    }

    private static func parsePercentageDelta(_ raw: String?) -> Float? {
        guard let raw, !raw.isEmpty else { return nil }
        if let pct = parseAbsolutePercentage(raw), pct > 0, pct <= 0.8 { return pct }
        return nil
    }

    private static func runAppleScript(_ source: String) -> (ok: Bool, output: String) {
        let res = runProcess("/usr/bin/osascript", args: ["-e", source])
        return (res.exitCode == 0, res.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func runProcess(_ path: String, args: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            return (
                proc.terminationStatus,
                String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? ""
            )
        } catch {
            return (-1, "", error.localizedDescription)
        }
    }
}

// MARK: - English & Arabic System Control Fast-Path Parser

enum SystemControlIntent {
    private static func extractPercent(_ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"\b(\d{1,3})\s*(?:%|percent|في\s*المية|بالمئة|بالميه)?\b"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(match.range(at: 1), in: text),
              let v = Int(text[r]), (0...100).contains(v) else { return nil }
        return "\(v)%"
    }

    static func parse(_ raw: String) -> AgentStep? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 220 else { return nil }
        let lower = trimmed.lowercased()

        // Never hijack overlay styling commands ("change overlay color", "dark blue card").
        if lower.contains("overlay") || lower.contains("text card") || lower.contains("highlight color") {
            return nil
        }

        // --- ARABIC FAST-PATH ---
        if trimmed.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) {
            return parseArabic(trimmed)
        }

        // --- QUERIES (Read-Only System Status) ---
        if lower.range(of: #"^(?:what(?:'s| is)\s+(?:my\s+|the\s+)?|check\s+(?:my\s+|the\s+)?|show\s+(?:me\s+)?(?:my\s+|the\s+)?|how\s+much\s+)(?:battery|charge|power)(?:\s+(?:level|percentage|percent|status|left|remaining))?$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Checking battery status", action: .systemQuery(topic: "battery"))
        }
        if lower.range(of: #"^(?:what(?:'s| is)\s+(?:my\s+|the\s+)?|check\s+(?:my\s+|the\s+)?)(?:screen\s+)?brightness(?:\s+level)?$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Checking screen brightness", action: .systemQuery(topic: "brightness"))
        }
        if lower.range(of: #"^(?:what(?:'s| is)\s+(?:my\s+|the\s+)?|check\s+(?:my\s+|the\s+)?)(?:sound\s+|system\s+)?volume(?:\s+level)?$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Checking system volume", action: .systemQuery(topic: "volume"))
        }
        if lower.range(of: #"^(?:what(?:'s| is)\s+(?:my\s+|the\s+)?|check\s+(?:my\s+|the\s+)?)(?:wi-?fi|network)(?:\s+status|\s+name|\s+connected)?$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Checking Wi-Fi status", action: .systemQuery(topic: "wifi"))
        }
        if lower.range(of: #"^(?:is\s+bluetooth\s+on|check\s+bluetooth(?:\s+status)?|what(?:'s| is)\s+(?:my\s+)?bluetooth\s+status)$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Checking Bluetooth status", action: .systemQuery(topic: "bluetooth"))
        }
        if lower.range(of: #"^(?:how\s+much\s+(?:disk\s+|storage\s+)?space|check\s+(?:my\s+)?(?:disk|storage)(?:\s+space)?|what(?:'s| is)\s+(?:my\s+)?storage)$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Checking available storage", action: .systemQuery(topic: "storage"))
        }
        if lower.range(of: #"^(?:what(?:'s| is)\s+(?:my\s+)?system\s+status|check\s+system\s+status|mac\s+status)$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Checking macOS system status", action: .systemQuery(topic: "overview"))
        }

        // --- DISPLAY BRIGHTNESS ---
        if lower.contains("brightness") && !lower.contains("keyboard") {
            if let pct = extractPercent(lower),
               lower.range(of: #"\b(?:set|make|put|change|to)\b"#, options: .regularExpression) != nil {
                return AgentStep(thought: "Setting screen brightness to \(pct)",
                                 action: .systemControl(category: "brightness", operation: "set", target: nil, value: pct))
            }
            if lower.range(of: #"\b(?:max|maximum|full|100)\b"#, options: .regularExpression) != nil {
                return AgentStep(thought: "Setting screen brightness to maximum",
                                 action: .systemControl(category: "brightness", operation: "max", target: nil, value: nil))
            }
            if lower.range(of: #"\b(?:min|minimum|lowest)\b"#, options: .regularExpression) != nil {
                return AgentStep(thought: "Setting screen brightness to minimum",
                                 action: .systemControl(category: "brightness", operation: "min", target: nil, value: nil))
            }
            if lower.range(of: #"\b(?:increase|raise|turn\s+up|up|higher|more|boost|brighten)\b"#, options: .regularExpression) != nil {
                let byPct = lower.contains("by ") ? extractPercent(lower) : nil
                return AgentStep(thought: "Increasing screen brightness",
                                 action: .systemControl(category: "brightness", operation: "increase", target: nil, value: byPct))
            }
            if lower.range(of: #"\b(?:decrease|lower|turn\s+down|down|less|dim|reduce)\b"#, options: .regularExpression) != nil {
                let byPct = lower.contains("by ") ? extractPercent(lower) : nil
                return AgentStep(thought: "Decreasing screen brightness",
                                 action: .systemControl(category: "brightness", operation: "decrease", target: nil, value: byPct))
            }
        }
        if lower.range(of: #"^(?:dim|brighten)\s+(?:the\s+)?(?:screen|display)$"#, options: .regularExpression) != nil {
            let op = lower.hasPrefix("dim") ? "decrease" : "increase"
            return AgentStep(thought: op == "increase" ? "Increasing screen brightness" : "Decreasing screen brightness",
                             action: .systemControl(category: "brightness", operation: op, target: nil, value: nil))
        }

        // --- KEYBOARD BACKLIGHT ---
        if lower.contains("keyboard") && (lower.contains("brightness") || lower.contains("backlight")) {
            let val: String
            if lower.contains("off") { val = "off" }
            else if lower.range(of: #"\b(?:down|decrease|lower|dim|reduce)\b"#, options: .regularExpression) != nil { val = "down" }
            else { val = "up" }
            return AgentStep(thought: "Adjusting keyboard backlight",
                             action: .systemControl(category: "keyboard", operation: "backlight", target: nil, value: val))
        }

        // --- VOLUME & MUTE ---
        if lower.range(of: #"^(?:mute|silence)(?:\s+(?:the\s+)?(?:system\s+|mac\s+)?(?:sound|audio|volume|speakers?))?$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Muting system audio",
                             action: .systemControl(category: "volume", operation: "mute", target: nil, value: nil))
        }
        if lower.range(of: #"^unmute(?:\s+(?:the\s+)?(?:system\s+|mac\s+)?(?:sound|audio|volume|speakers?))?$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Unmuting system audio",
                             action: .systemControl(category: "volume", operation: "unmute", target: nil, value: nil))
        }
        if lower.contains("volume") || lower.range(of: #"\b(?:turn\s+(?:up|down)\s+(?:the\s+)?(?:sound|audio))\b"#, options: .regularExpression) != nil {
            if let pct = extractPercent(lower),
               lower.range(of: #"\b(?:set|make|put|change|to)\b"#, options: .regularExpression) != nil {
                return AgentStep(thought: "Setting volume to \(pct)",
                                 action: .systemControl(category: "volume", operation: "set", target: nil, value: pct))
            }
            if lower.range(of: #"\b(?:max|maximum|full)\b"#, options: .regularExpression) != nil {
                return AgentStep(thought: "Setting volume to maximum",
                                 action: .systemControl(category: "volume", operation: "max", target: nil, value: nil))
            }
            if lower.range(of: #"\b(?:increase|raise|turn\s+up|up|louder|higher|more)\b"#, options: .regularExpression) != nil {
                let byPct = lower.contains("by ") ? extractPercent(lower) : nil
                return AgentStep(thought: "Increasing volume",
                                 action: .systemControl(category: "volume", operation: "increase", target: nil, value: byPct))
            }
            if lower.range(of: #"\b(?:decrease|lower|turn\s+down|down|quieter|softer|less|reduce)\b"#, options: .regularExpression) != nil {
                let byPct = lower.contains("by ") ? extractPercent(lower) : nil
                return AgentStep(thought: "Decreasing volume",
                                 action: .systemControl(category: "volume", operation: "decrease", target: nil, value: byPct))
            }
        }
        if let regex = try? NSRegularExpression(pattern: #"(?i)^switch\s+(?:the\s+)?(?:audio|sound)(?:\s+output)?\s+to\s+(.+)$"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let r = Range(m.range(at: 1), in: trimmed) {
            let dev = String(trimmed[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !dev.isEmpty {
                return AgentStep(thought: "Switching audio output to \(dev)",
                                 action: .systemControl(category: "audio", operation: "switch_output", target: dev, value: nil))
            }
        }

        // --- APPEARANCE & NIGHT SHIFT ---
        if lower.range(of: #"\bdark\s+mode\b"#, options: .regularExpression) != nil {
            let val = lower.range(of: #"\b(?:off|disable)\b"#, options: .regularExpression) != nil ? "light"
                : (lower.contains("toggle") ? "toggle" : "dark")
            return AgentStep(thought: val == "light" ? "Switching to Light Mode" : "Switching to Dark Mode",
                             action: .systemControl(category: "appearance", operation: "dark_mode", target: nil, value: val))
        }
        if lower.range(of: #"\blight\s+mode\b"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Switching to Light Mode",
                             action: .systemControl(category: "appearance", operation: "dark_mode", target: nil, value: "light"))
        }
        if lower.contains("night shift") {
            let val = lower.range(of: #"\b(?:off|disable)\b"#, options: .regularExpression) != nil ? "off" : "on"
            return AgentStep(thought: "Setting Night Shift \(val)",
                             action: .systemControl(category: "display", operation: "night_shift", target: nil, value: val))
        }

        // --- WI-FI & BLUETOOTH ---
        if lower.range(of: #"^(?:turn|switch|set|enable|disable|toggle)\s+(?:on\s+|off\s+)?wi-?fi(?:\s+(?:on|off))?$"#, options: .regularExpression) != nil {
            let val = lower.range(of: #"\b(?:off|disable)\b"#, options: .regularExpression) != nil ? "off"
                : (lower.contains("toggle") ? "toggle" : "on")
            return AgentStep(thought: "Turning Wi-Fi \(val)",
                             action: .systemControl(category: "wifi", operation: val, target: nil, value: val))
        }
        if lower.range(of: #"^(?:turn|switch|set|enable|disable|toggle)\s+(?:on\s+|off\s+)?bluetooth(?:\s+(?:on|off))?$"#, options: .regularExpression) != nil {
            let val = lower.range(of: #"\b(?:off|disable)\b"#, options: .regularExpression) != nil ? "off"
                : (lower.contains("toggle") ? "toggle" : "on")
            return AgentStep(thought: "Turning Bluetooth \(val)",
                             action: .systemControl(category: "bluetooth", operation: val, target: nil, value: val))
        }

        // --- FOCUS / DO NOT DISTURB ---
        if lower.range(of: #"\b(?:do\s+not\s+disturb|dnd)\b"#, options: .regularExpression) != nil {
            let val = lower.range(of: #"\b(?:off|disable)\b"#, options: .regularExpression) != nil ? "off"
                : (lower.contains("toggle") ? "toggle" : "on")
            return AgentStep(thought: "Turning Do Not Disturb \(val)",
                             action: .systemControl(category: "focus", operation: val, target: "Do Not Disturb", value: val))
        }

        // --- LOCK / SLEEP / POWER ---
        if lower.range(of: #"^lock(?:\s+(?:the|my))?\s+(?:screen|mac|computer)$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Locking the screen",
                             action: .systemControl(category: "power", operation: "lock_screen", target: nil, value: nil))
        }
        if lower.range(of: #"^(?:put\s+(?:the\s+)?(?:display|screen)\s+to\s+sleep|sleep\s+(?:the\s+)?(?:display|screen)|turn\s+off\s+(?:the\s+)?(?:display|screen))$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Putting display to sleep",
                             action: .systemControl(category: "power", operation: "display_sleep", target: nil, value: nil))
        }
        if lower.range(of: #"^(?:put\s+(?:my\s+|the\s+)?mac\s+to\s+sleep|sleep\s+(?:my\s+|the\s+)?mac)$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Putting Mac to sleep",
                             action: .systemControl(category: "power", operation: "sleep_mac", target: nil, value: nil))
        }
        if lower.range(of: #"^(?:restart|reboot)\s+(?:my\s+|the\s+)?(?:mac|computer)$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Restarting Mac",
                             action: .systemControl(category: "power", operation: "restart", target: nil, value: nil))
        }
        if lower.range(of: #"^(?:shut\s*down|power\s+off)\s+(?:my\s+|the\s+)?(?:mac|computer)$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Shutting down Mac",
                             action: .systemControl(category: "power", operation: "shutdown", target: nil, value: nil))
        }
        if lower.range(of: #"\b(?:keep\s+(?:my\s+|the\s+)?mac\s+awake|prevent\s+sleep|caffeinate)\b"#, options: .regularExpression) != nil {
            let val = lower.range(of: #"\b(?:off|stop|disable)\b"#, options: .regularExpression) != nil ? "off" : "on"
            return AgentStep(thought: val == "on" ? "Enabling keep-awake mode" : "Disabling keep-awake mode",
                             action: .systemControl(category: "power", operation: "keep_awake", target: nil, value: val))
        }

        // --- DOCK, STAGE MANAGER, FINDER, KEYBOARD LANGUAGE, TRACKPAD ---
        if lower.contains("dock") && (lower.contains("auto") || lower.contains("hide") || lower.contains("show")) {
            let val = lower.range(of: #"\b(?:off|disable|show|unhide)\b"#, options: .regularExpression) != nil ? "off" : "on"
            return AgentStep(thought: "Updating Dock auto-hide",
                             action: .systemControl(category: "dock", operation: "autohide", target: nil, value: val))
        }
        if lower.contains("dock") && lower.range(of: #"\b(left|right|bottom)\b"#, options: .regularExpression) != nil {
            let pos = lower.contains("left") ? "left" : (lower.contains("right") ? "right" : "bottom")
            return AgentStep(thought: "Moving Dock to \(pos)",
                             action: .systemControl(category: "dock", operation: "position", target: nil, value: pos))
        }
        if lower.contains("stage manager") {
            let val = lower.range(of: #"\b(?:off|disable)\b"#, options: .regularExpression) != nil ? "off"
                : (lower.contains("toggle") ? "toggle" : "on")
            return AgentStep(thought: "Setting Stage Manager \(val)",
                             action: .systemControl(category: "stage_manager", operation: "stage_manager", target: nil, value: val))
        }
        if lower.contains("hidden files") {
            let val = lower.range(of: #"\b(?:hide|off|disable)\b"#, options: .regularExpression) != nil ? "off" : "on"
            return AgentStep(thought: val == "on" ? "Showing hidden files in Finder" : "Hiding hidden files in Finder",
                             action: .systemControl(category: "finder", operation: "hidden_files", target: nil, value: val))
        }
        if lower.range(of: #"^empty\s+(?:the\s+)?trash$"#, options: .regularExpression) != nil {
            return AgentStep(thought: "Emptying the Trash",
                             action: .systemControl(category: "finder", operation: "empty_trash", target: nil, value: nil))
        }
        if lower.contains("natural scrolling") {
            let val = lower.range(of: #"\b(?:off|disable)\b"#, options: .regularExpression) != nil ? "off" : "on"
            return AgentStep(thought: "Setting Natural Scrolling \(val)",
                             action: .systemControl(category: "trackpad", operation: "natural_scrolling", target: nil, value: val))
        }
        if lower.range(of: #"^(?:switch|change)\s+(?:the\s+)?keyboard(?:\s+(?:language|layout|input))?\s+to\s+([a-z]+)$"#, options: .regularExpression) != nil {
            let lang = lower.split(separator: " ").last.map(String.init) ?? "next"
            return AgentStep(thought: "Switching keyboard layout to \(lang.capitalized)",
                             action: .systemControl(category: "keyboard", operation: "input_source", target: lang, value: nil))
        }
        if lower.range(of: #"^(?:play\s+or\s+pause|pause\s+(?:the\s+)?music|resume\s+(?:the\s+)?music|next\s+track|previous\s+track)$"#, options: .regularExpression) != nil {
            let op = lower.contains("next") ? "next" : (lower.contains("previous") ? "previous" : "play_pause")
            return AgentStep(thought: "Controlling media playback",
                             action: .systemControl(category: "media", operation: op, target: nil, value: nil))
        }

        return nil
    }

    private static func parseArabic(_ text: String) -> AgentStep? {
        // Brightness: ارفع السطوع / زود الإضاءة / قلل السطوع / خلي السطوع 70%
        if text.contains("سطوع") || text.contains("الاضاءة") || text.contains("الإضاءة") || text.contains("اضاءة الشاشة") || text.contains("إضاءة الشاشة") {
            if let pct = extractPercent(text) {
                return AgentStep(thought: "ضبط سطوع الشاشة إلى \(pct)",
                                 action: .systemControl(category: "brightness", operation: "set", target: nil, value: pct))
            }
            if ["ارفع", "زود", "علي", "أعلى", "زيادة", "اعلى"].contains(where: { text.contains($0) }) {
                return AgentStep(thought: "زيادة سطوع الشاشة",
                                 action: .systemControl(category: "brightness", operation: "increase", target: nil, value: nil))
            }
            if ["قلل", "خفض", "وطي", "نقص", "اقل", "أقل"].contains(where: { text.contains($0) }) {
                return AgentStep(thought: "تقليل سطوع الشاشة",
                                 action: .systemControl(category: "brightness", operation: "decrease", target: nil, value: nil))
            }
        }
        // Volume / Mute: ارفع الصوت / وطي الصوت / اكتم الصوت / فك الكتم
        if text.contains("اكتم الصوت") || text.contains("كتم الصوت") || text.contains("صامت") {
            return AgentStep(thought: "كتم صوت النظام",
                             action: .systemControl(category: "volume", operation: "mute", target: nil, value: nil))
        }
        if text.contains("فك الكتم") || text.contains("شغل الصوت") || text.contains("الغاء الكتم") || text.contains("إلغاء الكتم") {
            return AgentStep(thought: "إلغاء كتم الصوت",
                             action: .systemControl(category: "volume", operation: "unmute", target: nil, value: nil))
        }
        if text.contains("الصوت") || text.contains("صوت الجهاز") {
            if let pct = extractPercent(text) {
                return AgentStep(thought: "ضبط الصوت إلى \(pct)",
                                 action: .systemControl(category: "volume", operation: "set", target: nil, value: pct))
            }
            if ["ارفع", "زود", "علي", "أعلى"].contains(where: { text.contains($0) }) {
                return AgentStep(thought: "رفع الصوت",
                                 action: .systemControl(category: "volume", operation: "increase", target: nil, value: nil))
            }
            if ["قلل", "خفض", "وطي", "نقص"].contains(where: { text.contains($0) }) {
                return AgentStep(thought: "خفض الصوت",
                                 action: .systemControl(category: "volume", operation: "decrease", target: nil, value: nil))
            }
        }
        // Dark / Light mode
        if text.contains("الوضع الداكن") || text.contains("الوضع الليلي") || text.contains("دارك مود") {
            let off = ["أوقف", "اوقف", "اغلق", "أغلق", "اطفي", "اقفل", "الغ"].contains(where: { text.contains($0) })
            return AgentStep(thought: off ? "التبديل إلى الوضع الفاتح" : "تفعيل الوضع الداكن",
                             action: .systemControl(category: "appearance", operation: "dark_mode", target: nil, value: off ? "light" : "dark"))
        }
        if text.contains("الوضع الفاتح") || text.contains("الوضع النهاري") {
            return AgentStep(thought: "التبديل إلى الوضع الفاتح",
                             action: .systemControl(category: "appearance", operation: "dark_mode", target: nil, value: "light"))
        }
        // Battery query
        if text.contains("البطارية") || text.contains("الشحن") {
            return AgentStep(thought: "فحص حالة البطارية", action: .systemQuery(topic: "battery"))
        }
        // Wi-Fi / Bluetooth
        if text.contains("واي فاي") || text.contains("الواي فاي") {
            let off = ["أوقف", "اوقف", "اطفي", "اقفل", "اغلق", "أغلق"].contains(where: { text.contains($0) })
            return AgentStep(thought: off ? "إيقاف الواي فاي" : "تشغيل الواي فاي",
                             action: .systemControl(category: "wifi", operation: off ? "off" : "on", target: nil, value: off ? "off" : "on"))
        }
        if text.contains("بلوتوث") || text.contains("البلوتوث") {
            let off = ["أوقف", "اوقف", "اطفي", "اقفل", "اغلق", "أغلق"].contains(where: { text.contains($0) })
            return AgentStep(thought: off ? "إيقاف البلوتوث" : "تشغيل البلوتوث",
                             action: .systemControl(category: "bluetooth", operation: off ? "off" : "on", target: nil, value: off ? "off" : "on"))
        }
        // Lock screen
        if text.contains("اقفل الشاشة") || text.contains("قفل الشاشة") || text.contains("أقفل الشاشة") {
            return AgentStep(thought: "قفل الشاشة",
                             action: .systemControl(category: "power", operation: "lock_screen", target: nil, value: nil))
        }
        // Keyboard language
        if (text.contains("لوحة المفاتيح") || text.contains("الكيبورد") || text.contains("اللغة")) && (text.contains("حول") || text.contains("غير")) {
            let lang = text.contains("عربي") || text.contains("العربية") ? "arabic" : (text.contains("انجليزي") || text.contains("إنجليزي") ? "english" : "next")
            return AgentStep(thought: "تبديل لغة لوحة المفاتيح",
                             action: .systemControl(category: "keyboard", operation: "input_source", target: lang, value: nil))
        }
        return nil
    }
}
#endif
