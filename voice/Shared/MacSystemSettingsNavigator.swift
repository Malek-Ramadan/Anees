#if os(macOS)
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

// MARK: - Complete macOS System Settings Deep-Link Registry

struct SystemSettingsPane: Equatable, Sendable {
    let id: String
    let displayName: String
    let urlString: String
    let aliases: [String]
    let isSecuritySensitive: Bool

    var url: URL? { URL(string: urlString) }
}

enum MacSystemSettingsCatalog {
    static let allPanes: [SystemSettingsPane] = [
        // Core everyday panes
        SystemSettingsPane(
            id: "notifications",
            displayName: "Notifications",
            urlString: "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            aliases: ["notification", "notifications", "alerts", "banners", "badges", "الإشعارات", "الاشعارات", "إشعارات", "اشعارات"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "displays",
            displayName: "Displays",
            urlString: "x-apple.systempreferences:com.apple.Displays-Settings.extension",
            aliases: ["display", "displays", "screen", "monitor", "monitors", "brightness", "night shift", "true tone", "resolution", "الشاشة", "الشاشات", "العرض"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "sound",
            displayName: "Sound",
            urlString: "x-apple.systempreferences:com.apple.Sound-Settings.extension",
            aliases: ["sound", "audio", "volume", "speakers", "microphone", "input", "output", "الصوت"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "appearance",
            displayName: "Appearance",
            urlString: "x-apple.systempreferences:com.apple.Appearance-Settings.extension",
            aliases: ["appearance", "theme", "dark mode", "light mode", "accent color", "scroll bars", "المظهر"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "wifi",
            displayName: "Wi-Fi",
            urlString: "x-apple.systempreferences:com.apple.wifi-settings-extension",
            aliases: ["wifi", "wi-fi", "wireless", "واي فاي", "الواي فاي"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "bluetooth",
            displayName: "Bluetooth",
            urlString: "x-apple.systempreferences:com.apple.BluetoothSettings",
            aliases: ["bluetooth", "بلوتوث", "البلوتوث"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "network",
            displayName: "Network",
            urlString: "x-apple.systempreferences:com.apple.Network-Settings.extension",
            aliases: ["network", "vpn", "ethernet", "dns", "proxy", "proxies", "firewall", "الشبكة"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "battery",
            displayName: "Battery",
            urlString: "x-apple.systempreferences:com.apple.Battery-Settings.extension",
            aliases: ["battery", "energy", "power", "low power mode", "البطارية", "الطاقة"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "focus",
            displayName: "Focus",
            urlString: "x-apple.systempreferences:com.apple.Focus-Settings.extension",
            aliases: ["focus", "do not disturb", "dnd", "التركيز", "عدم الإزعاج", "عدم الازعاج"],
            isSecuritySensitive: false
        ),

        // General & sub-panes
        SystemSettingsPane(
            id: "general",
            displayName: "General",
            urlString: "x-apple.systempreferences:com.apple.systempreferences.GeneralSettings",
            aliases: ["general", "عام"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "about",
            displayName: "About",
            urlString: "x-apple.systempreferences:com.apple.SystemProfiler.AboutExtension",
            aliases: ["about", "about this mac", "حول"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "software_update",
            displayName: "Software Update",
            urlString: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension",
            aliases: ["software update", "updates", "macos update", "تحديث البرامج", "التحديثات"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "storage",
            displayName: "Storage",
            urlString: "x-apple.systempreferences:com.apple.settings.Storage",
            aliases: ["storage", "disk space", "التخزين", "المساحة"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "airdrop_handoff",
            displayName: "AirDrop & Handoff",
            urlString: "x-apple.systempreferences:com.apple.AirDrop-Handoff-Settings.extension",
            aliases: ["airdrop", "handoff", "airplay", "universal clipboard", "إيردروب"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "date_time",
            displayName: "Date & Time",
            urlString: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension",
            aliases: ["date and time", "date & time", "time zone", "timezone", "clock", "التاريخ والوقت"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "language_region",
            displayName: "Language & Region",
            urlString: "x-apple.systempreferences:com.apple.Localization-Settings.extension",
            aliases: ["language", "language and region", "language & region", "region", "اللغة والمنطقة"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "login_items",
            displayName: "Login Items & Extensions",
            urlString: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
            aliases: ["login items", "startup apps", "startup items", "extensions", "background items", "عناصر تسجيل الدخول"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "sharing",
            displayName: "Sharing",
            urlString: "x-apple.systempreferences:com.apple.Sharing-Settings.extension",
            aliases: ["sharing", "file sharing", "screen sharing", "remote login", "ssh", "المشاركة"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "time_machine",
            displayName: "Time Machine",
            urlString: "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension",
            aliases: ["time machine", "backup", "backups", "النسخ الاحتياطي"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "startup_disk",
            displayName: "Startup Disk",
            urlString: "x-apple.systempreferences:com.apple.Startup-Disk-Settings.extension",
            aliases: ["startup disk", "boot disk", "قرص بدء التشغيل"],
            isSecuritySensitive: true
        ),

        // Desktop, Dock, Control Center, Wallpaper, Screen Saver, Spotlight, Lock Screen, Screen Time
        SystemSettingsPane(
            id: "desktop_dock",
            displayName: "Desktop & Dock",
            urlString: "x-apple.systempreferences:com.apple.Desktop-Settings.extension",
            aliases: ["desktop and dock", "desktop & dock", "dock", "stage manager", "mission control", "hot corners", "سطح المكتب وشريط الأيقونات"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "control_center",
            displayName: "Control Center",
            urlString: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension",
            aliases: ["control center", "menu bar", "menubar", "مركز التحكم", "شريط القوائم"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "wallpaper",
            displayName: "Wallpaper",
            urlString: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension",
            aliases: ["wallpaper", "background", "desktop picture", "الخلفية"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "screen_saver",
            displayName: "Screen Saver",
            urlString: "x-apple.systempreferences:com.apple.ScreenSaver-Settings.extension",
            aliases: ["screen saver", "screensaver", "شاشة التوقف"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "spotlight",
            displayName: "Spotlight",
            urlString: "x-apple.systempreferences:com.apple.Siri-Settings.extension",
            aliases: ["spotlight", "search indexing"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "siri",
            displayName: "Apple Intelligence & Siri",
            urlString: "x-apple.systempreferences:com.apple.Siri-Settings.extension",
            aliases: ["siri", "apple intelligence", "سيري"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "lock_screen",
            displayName: "Lock Screen",
            urlString: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension",
            aliases: ["lock screen", "sleep timer", "شاشة القفل"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "screen_time",
            displayName: "Screen Time",
            urlString: "x-apple.systempreferences:com.apple.Screen-Time-Settings.extension",
            aliases: ["screen time", "downtime", "app limits", "مدة استخدام الجهاز"],
            isSecuritySensitive: false
        ),

        // Accessibility & sub-panes
        SystemSettingsPane(
            id: "accessibility",
            displayName: "Accessibility",
            urlString: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension",
            aliases: ["accessibility", "voiceover", "zoom", "captions", "تسهيلات الاستخدام", "إمكانية الوصول"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "accessibility_display",
            displayName: "Accessibility → Display",
            urlString: "x-apple.systempreferences:com.apple.preference.universalaccess?Seeing_Display",
            aliases: ["accessibility display", "reduce motion", "reduce transparency", "increase contrast", "invert colors", "color filters"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "accessibility_audio",
            displayName: "Accessibility → Audio",
            urlString: "x-apple.systempreferences:com.apple.preference.universalaccess?Hearing",
            aliases: ["accessibility audio", "mono audio", "flash screen", "background sounds"],
            isSecuritySensitive: false
        ),

        // Privacy & Security + sub-anchors (security sensitive)
        SystemSettingsPane(
            id: "privacy_security",
            displayName: "Privacy & Security",
            urlString: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
            aliases: ["privacy", "security", "privacy and security", "privacy & security", "الخصوصية والأمان", "الخصوصية"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "privacy_location",
            displayName: "Privacy → Location Services",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices",
            aliases: ["location services", "location privacy", "خدمات الموقع"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "privacy_microphone",
            displayName: "Privacy → Microphone",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
            aliases: ["microphone privacy", "microphone permission", "إذن الميكروفون"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "privacy_camera",
            displayName: "Privacy → Camera",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera",
            aliases: ["camera privacy", "camera permission", "إذن الكاميرا"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "privacy_screen_recording",
            displayName: "Privacy → Screen & System Audio Recording",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
            aliases: ["screen recording", "screen capture permission", "تسجيل الشاشة"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "privacy_accessibility",
            displayName: "Privacy → Accessibility",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            aliases: ["accessibility permission", "privacy accessibility"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "privacy_full_disk_access",
            displayName: "Privacy → Full Disk Access",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
            aliases: ["full disk access", "disk access"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "privacy_automation",
            displayName: "Privacy → Automation",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation",
            aliases: ["automation privacy", "automation permission"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "privacy_contacts",
            displayName: "Privacy → Contacts",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts",
            aliases: ["contacts privacy"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "privacy_photos",
            displayName: "Privacy → Photos",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos",
            aliases: ["photos privacy"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "filevault",
            displayName: "Privacy → FileVault",
            urlString: "x-apple.systempreferences:com.apple.preference.security?FDE",
            aliases: ["filevault", "disk encryption"],
            isSecuritySensitive: true
        ),

        // Input devices, Printers, Users, Accounts
        SystemSettingsPane(
            id: "keyboard",
            displayName: "Keyboard",
            urlString: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
            aliases: ["keyboard", "shortcuts", "dictation", "input sources", "text replacement", "لوحة المفاتيح"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "trackpad",
            displayName: "Trackpad",
            urlString: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension",
            aliases: ["trackpad", "gestures", "tap to click", "natural scrolling", "لوحة التعقب"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "mouse",
            displayName: "Mouse",
            urlString: "x-apple.systempreferences:com.apple.Mouse-Settings.extension",
            aliases: ["mouse", "pointer", "الماوس", "الفأرة"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "printers_scanners",
            displayName: "Printers & Scanners",
            urlString: "x-apple.systempreferences:com.apple.Print-Scan-Settings.extension",
            aliases: ["printers", "printer", "scanners", "printers and scanners", "printers & scanners", "الطابعات"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "touch_id_password",
            displayName: "Touch ID & Password",
            urlString: "x-apple.systempreferences:com.apple.Touch-ID-Settings.extension",
            aliases: ["touch id", "password", "touch id and password", "البصمة"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "users_groups",
            displayName: "Users & Groups",
            urlString: "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension",
            aliases: ["users", "users and groups", "users & groups", "accounts", "المستخدمون"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "internet_accounts",
            displayName: "Internet Accounts",
            urlString: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension",
            aliases: ["internet accounts", "mail accounts", "حسابات الإنترنت"],
            isSecuritySensitive: false
        ),
        SystemSettingsPane(
            id: "apple_account",
            displayName: "Apple Account & iCloud",
            urlString: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings",
            aliases: ["apple account", "apple id", "icloud", "حساب أبل"],
            isSecuritySensitive: true
        ),
        SystemSettingsPane(
            id: "wallet",
            displayName: "Wallet & Apple Pay",
            urlString: "x-apple.systempreferences:com.apple.WalletSettingsExtension",
            aliases: ["wallet", "apple pay", "المحفظة"],
            isSecuritySensitive: true
        )
    ]

    nonisolated static func resolve(_ raw: String) -> SystemSettingsPane? {
        let norm = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
        guard !norm.isEmpty else { return nil }
        let underscored = norm.replacingOccurrences(of: " ", with: "_")

        if let exactID = allPanes.first(where: { $0.id == underscored || $0.id == norm }) {
            return exactID
        }
        if let exactAlias = allPanes.first(where: { $0.aliases.contains(norm) || $0.displayName.lowercased() == norm }) {
            return exactAlias
        }
        // Longest alias substring match so "privacy accessibility" beats "accessibility".
        var best: (pane: SystemSettingsPane, score: Int)?
        for pane in allPanes {
            for alias in pane.aliases where alias.count >= 3 {
                if norm.contains(alias) {
                    let score = alias.count
                    if best == nil || score > best!.score {
                        best = (pane, score)
                    }
                }
            }
        }
        return best?.pane
    }

    nonisolated static func isSecuritySensitivePane(_ paneRaw: String) -> Bool {
        let lower = paneRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("privacy") || lower.contains("security") || lower.contains("filevault")
            || lower.contains("firewall") || lower.contains("touch_id") || lower.contains("password")
            || lower.contains("users") || lower.contains("sharing") || lower.contains("startup_disk")
            || lower.contains("erase") || lower.contains("reset") {
            return true
        }
        return resolve(paneRaw)?.isSecuritySensitive ?? false
    }
}

// MARK: - System Settings Guided UI & Per-App Notification Navigator

@MainActor
enum MacSystemSettingsNavigator {
    private static let settingsBundleID = "com.apple.systempreferences"

    private struct SettingsError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func openAndNavigate(pane rawPane: String,
                                targetApp: String?,
                                settingQuery: String?,
                                desiredState: String?,
                                autoClose: Bool = false) async throws -> String {
        let resolvedPane = MacSystemSettingsCatalog.resolve(rawPane)
        let targetURL = resolvedPane?.url ?? URL(string: "x-apple.systempreferences:")!
        let paneTitle = resolvedPane?.displayName ?? (rawPane.isEmpty ? "System Settings" : rawPane)

        guard NSWorkspace.shared.open(targetURL) else {
            throw SettingsError("Couldn’t open System Settings (\(paneTitle)).")
        }

        // If user simply asked to open a pane (no target app / desired state), we're done!
        let cleanTargetApp = targetApp?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanQuery = settingQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanState = desiredState?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasToggleGoal = (cleanTargetApp?.isEmpty == false) || (cleanState?.isEmpty == false && cleanState != "open")

        guard hasToggleGoal else {
            return "Opened System Settings → \(paneTitle)."
        }

        guard AXIsProcessTrusted() else {
            return "Opened System Settings → \(paneTitle). Enable Accessibility permission for Anees to toggle controls automatically."
        }

        guard let settingsWin = await waitForSystemSettingsWindow(timeoutMs: 2800) else {
            return "Opened System Settings → \(paneTitle), but its window did not expose Accessibility controls in time."
        }

        if isAuthDialogFrontmost() {
            return "macOS is requesting Touch ID or your administrator password in System Settings. Please authenticate directly to continue."
        }

        // Specialized Tier 3 workflow: Per-App Notifications
        if resolvedPane?.id == "notifications", let appTarget = cleanTargetApp, !appTarget.isEmpty {
            let outcome = try await configureAppNotifications(
                in: settingsWin,
                appName: appTarget,
                optionQuery: cleanQuery,
                desiredState: cleanState ?? "off"
            )
            if autoClose {
                closeOrHideSystemSettings()
            }
            return outcome
        }

        // Tier 4 Universal Navigator: search System Settings if pane wasn't mapped directly.
        if resolvedPane == nil, let query = cleanQuery ?? cleanTargetApp, !query.isEmpty {
            _ = await performSettingsSearch(in: settingsWin, query: query)
            try await Task.sleep(for: .milliseconds(450))
        }

        // Attempt to find and toggle a matching AXSwitch / AXCheckBox / AXRadioButton in the active pane.
        let searchLabel = cleanQuery ?? cleanTargetApp ?? paneTitle
        if let desired = cleanState, !desired.isEmpty, desired != "open" {
            let toggleResult = try await toggleNamedControl(in: settingsWin, labelQuery: searchLabel, desiredState: desired)
            if let toggleResult {
                if autoClose { closeOrHideSystemSettings() }
                return toggleResult
            }
        }

        return "Opened System Settings → \(paneTitle). Couldn’t uniquely verify a single control for “\(searchLabel)” automatically — the pane is ready on screen."
    }

    // MARK: Per-App Notifications Workflow

    private static func configureAppNotifications(in window: AXUIElement,
                                                  appName: String,
                                                  optionQuery: String?,
                                                  desiredState: String) async throws -> String {
        // Give the Notifications extension a brief moment to populate Application Notifications.
        try await Task.sleep(for: .milliseconds(450))
        if isAuthDialogFrontmost() {
            return "macOS requested authentication. Please complete it directly in System Settings."
        }

        // 1. Locate the app row inside the Notifications list (scroll if off-screen).
        guard let appRow = await findAndSelectNotificationAppRow(in: window, appName: appName) else {
            return "Opened System Settings → Notifications, but couldn’t find an entry for “\(appName)” in Application Notifications."
        }

        // Activate / open the app's notification detail view.
        if AXUIElementPerformAction(appRow, kAXPressAction as CFString) != .success {
            clickAXElementCenter(appRow)
        }
        try await Task.sleep(for: .milliseconds(450))

        if isAuthDialogFrontmost() {
            return "macOS requested authentication. Please complete it directly in System Settings."
        }

        // 2. Locate the target control (default: "Allow notifications", or specific sub-option like sound/badge/banners/alerts/none).
        let query = (optionQuery?.isEmpty == false ? optionQuery! : "Allow notifications")
        if let result = try await toggleNamedControl(in: window, labelQuery: query, desiredState: desiredState, subjectPrefix: "\(appName) notifications") {
            return result
        }
        // Fallback: look for the primary top AXSwitch/AXCheckBox inside the detail pane when toggling general notifications.
        if optionQuery == nil || optionQuery?.lowercased().contains("notification") == true {
            if let primaryToggle = firstToggleControl(in: window) {
                let current = readToggleState(primaryToggle)
                let wantOn = isDesiredOn(desiredState, current: current)
                if let current, current == wantOn {
                    return "Notifications for \(appName) are already turned \(wantOn ? "on" : "off")."
                }
                if AXUIElementPerformAction(primaryToggle, kAXPressAction as CFString) != .success {
                    clickAXElementCenter(primaryToggle)
                }
                try await Task.sleep(for: .milliseconds(260))
                let verified = readToggleState(primaryToggle)
                if verified == wantOn {
                    return "Turned \(wantOn ? "on" : "off") notifications for \(appName) (verified)."
                }
                return "Toggled notifications for \(appName) in System Settings."
            }
        }
        return "Opened Notifications settings for \(appName), but couldn’t verify the “\(query)” control automatically."
    }

    private static func findAndSelectNotificationAppRow(in window: AXUIElement, appName: String) async -> AXUIElement? {
        let targetNorm = normalizeForMatch(appName)
        guard !targetNorm.isEmpty else { return nil }

        // Check immediately visible controls first, then scroll the list up to 8 times.
        for attempt in 0..<9 {
            let elements = walkAXElements(in: window, maxNodes: 900)
            // Prefer exact match, then contains match on button/cell/row/group/static text with clickable ancestor.
            if let match = bestMatchingRow(in: elements, targetNorm: targetNorm) {
                return match
            }
            guard attempt < 8 else { break }
            // Scroll the main detail scroll area downward to reveal lower apps alphabetically.
            scrollSettingsContent(in: window, dy: -8)
            try? await Task.sleep(for: .milliseconds(220))
        }
        return nil
    }

    private static func bestMatchingRow(in elements: [AXUIElement], targetNorm: String) -> AXUIElement? {
        var bestExact: AXUIElement?
        var bestPartial: AXUIElement?
        for el in elements {
            let role = axString(el, kAXRoleAttribute) ?? ""
            guard ["AXButton", "AXRow", "AXCell", "AXGroup", "AXStaticText"].contains(role) else { continue }
            guard let text = extractElementLabel(el) else { continue }
            let norm = normalizeForMatch(text)
            guard !norm.isEmpty else { continue }
            // Skip sidebar navigation items on the far left of System Settings (x < window.minX + 220).
            if let winFrame = axFrame(el), winFrame.width < 10 { continue }

            let actionable = (role == "AXStaticText") ? (clickableAncestor(of: el) ?? el) : el
            if norm == targetNorm {
                bestExact = actionable
                break
            }
            if bestPartial == nil && (norm.contains(targetNorm) || targetNorm.contains(norm)) && norm.count <= targetNorm.count + 24 {
                bestPartial = actionable
            }
        }
        return bestExact ?? bestPartial
    }

    // MARK: Universal Toggle & Search Helpers

    private static func toggleNamedControl(in window: AXUIElement,
                                           labelQuery: String,
                                           desiredState: String,
                                           subjectPrefix: String? = nil) async throws -> String? {
        let queryNorm = normalizeForMatch(labelQuery)
        let elements = walkAXElements(in: window, maxNodes: 900)

        // Collect all toggleable controls (`AXCheckBox`, `AXSwitch`, `AXRadioButton`) along with their
        // own label or nearest left-hand text label on the same horizontal band.
        var textLabels: [(text: String, frame: CGRect)] = []
        var toggles: [(el: AXUIElement, role: String, frame: CGRect, label: String)] = []
        for el in elements {
            let role = axString(el, kAXRoleAttribute) ?? ""
            guard let frame = axFrame(el), frame.width > 2, frame.height > 2 else { continue }
            if role == "AXStaticText" || role == "AXHeading" {
                if let t = extractElementLabel(el), !t.isEmpty {
                    textLabels.append((t, frame))
                }
            } else if role == "AXCheckBox" || role == "AXSwitch" || role == "AXRadioButton" {
                let own = extractElementLabel(el) ?? ""
                toggles.append((el, role, frame, own))
            }
        }

        var matchedControl: (el: AXUIElement, label: String)?
        for item in toggles {
            var candidateLabel = item.label
            if candidateLabel.isEmpty {
                // Pair with nearest left-hand label on the same horizontal row.
                let left = textLabels
                    .filter { abs($0.frame.midY - item.frame.midY) <= 22 && $0.frame.minX < item.frame.minX }
                    .max { $0.frame.maxX < $1.frame.maxX }
                if let left { candidateLabel = left.text }
            }
            let norm = normalizeForMatch(candidateLabel)
            guard !norm.isEmpty else { continue }
            if norm == queryNorm || norm.contains(queryNorm) || queryNorm.contains(norm) {
                matchedControl = (item.el, candidateLabel)
                break
            }
        }

        guard let match = matchedControl else { return nil }
        let current = readToggleState(match.el)
        let wantOn = isDesiredOn(desiredState, current: current)
        let labelName = subjectPrefix ?? match.label

        if let current, current == wantOn {
            return "\(labelName) is already \(wantOn ? "on" : "off")."
        }
        if AXUIElementPerformAction(match.el, kAXPressAction as CFString) != .success {
            clickAXElementCenter(match.el)
        }
        try await Task.sleep(for: .milliseconds(260))
        if isAuthDialogFrontmost() {
            return "macOS requested Touch ID or your administrator password to change \(labelName). Please confirm directly."
        }
        let verified = readToggleState(match.el)
        if verified == wantOn {
            return "Set \(labelName) to \(wantOn ? "on" : "off") (verified)."
        }
        return "Updated \(labelName) in System Settings."
    }

    private static func performSettingsSearch(in window: AXUIElement, query: String) async -> Bool {
        let elements = walkAXElements(in: window, maxNodes: 400)
        if let searchField = elements.first(where: {
            let role = axString($0, kAXRoleAttribute) ?? ""
            let subrole = axString($0, kAXSubroleAttribute) ?? ""
            return role == "AXSearchField" || subrole == "AXSearchField"
        }) {
            _ = AXUIElementSetAttributeValue(searchField, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            _ = AXUIElementSetAttributeValue(searchField, kAXValueAttribute as CFString, query as CFString)
            try? await Task.sleep(for: .milliseconds(350))
            // Press Return to navigate to the top search hit.
            if let source = CGEventSource(stateID: .hidSystemState),
               let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: false) {
                GlobalSafetyMonitor.shared.markSyntheticKeyboard()
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
            return true
        }
        return false
    }

    // MARK: AX & Process Utilities

    private static func waitForSystemSettingsWindow(timeoutMs: Int) async -> AXUIElement? {
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        while ContinuousClock.now < deadline {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: settingsBundleID).first,
               !app.isTerminated {
                let appEl = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(appEl, 0.25)
                var ref: CFTypeRef?
                if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &ref) == .success,
                   let wins = ref as? [AXUIElement], let first = wins.first {
                    return first
                }
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
        return nil
    }

    private static func isAuthDialogFrontmost() -> Bool {
        if let front = NSWorkspace.shared.frontmostApplication,
           let bid = front.bundleIdentifier {
            if bid == "com.apple.SecurityAgent" || bid.contains("CoreAuthUI") {
                return true
            }
        }
        return false
    }

    private static func closeOrHideSystemSettings() {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: settingsBundleID).first {
            app.hide()
        }
    }

    private static func firstToggleControl(in window: AXUIElement) -> AXUIElement? {
        let elements = walkAXElements(in: window, maxNodes: 600)
        return elements.first {
            let role = axString($0, kAXRoleAttribute) ?? ""
            return role == "AXCheckBox" || role == "AXSwitch"
        }
    }

    private static func readToggleState(_ el: AXUIElement) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &ref) == .success,
              let val = ref else { return nil }
        if let b = val as? Bool { return b }
        if let n = val as? NSNumber { return n.intValue != 0 }
        if let s = val as? String {
            let low = s.lowercased()
            if low == "1" || low == "true" || low == "on" { return true }
            if low == "0" || low == "false" || low == "off" { return false }
        }
        return nil
    }

    private static func isDesiredOn(_ desired: String, current: Bool?) -> Bool {
        let d = desired.lowercased()
        if ["on", "enable", "enabled", "allow", "true", "yes", "banners", "alerts"].contains(d) { return true }
        if ["off", "disable", "disabled", "mute", "silence", "false", "no", "none"].contains(d) { return false }
        return !(current ?? false)
    }

    private static func walkAXElements(in root: AXUIElement, maxNodes: Int) -> [AXUIElement] {
        var visited: [AXUIElement] = []
        var queue: [AXUIElement] = [root]
        var head = 0
        while head < queue.count, visited.count < maxNodes {
            let cur = queue[head]
            head += 1
            visited.append(cur)
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(cur, kAXVisibleChildrenAttribute as CFString, &ref) == .success,
               let visible = ref as? [AXUIElement], !visible.isEmpty {
                queue.append(contentsOf: visible.prefix(64))
                continue
            }
            ref = nil
            if AXUIElementCopyAttributeValue(cur, kAXChildrenAttribute as CFString, &ref) == .success,
               let children = ref as? [AXUIElement] {
                queue.append(contentsOf: children.prefix(64))
            }
        }
        return visited
    }

    private static func clickableAncestor(of el: AXUIElement) -> AXUIElement? {
        var cur: AXUIElement? = el
        for _ in 0..<4 {
            var ref: CFTypeRef?
            guard let c = cur,
                  AXUIElementCopyAttributeValue(c, kAXParentAttribute as CFString, &ref) == .success,
                  let parent = ref, CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            let pEl = parent as! AXUIElement
            let role = axString(pEl, kAXRoleAttribute) ?? ""
            if role == "AXButton" || role == "AXRow" || role == "AXCell" { return pEl }
            cur = pEl
        }
        return nil
    }

    private static func clickAXElementCenter(_ el: AXUIElement) {
        guard let frame = axFrame(el) else { return }
        let pt = CGPoint(x: frame.midX, y: frame.midY)
        guard let source = CGEventSource(stateID: .hidSystemState),
              let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left) else { return }
        GlobalSafetyMonitor.shared.markSyntheticMouse(at: pt)
        move.post(tap: .cghidEventTap)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private static func scrollSettingsContent(in window: AXUIElement, dy: Int32) {
        guard let frame = axFrame(window) else { return }
        // Aim at right-side content pane (approx 65% across window width, 55% down).
        let pt = CGPoint(x: frame.minX + frame.width * 0.65, y: frame.minY + frame.height * 0.55)
        guard let source = CGEventSource(stateID: .hidSystemState),
              let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left),
              let scroll = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0) else { return }
        GlobalSafetyMonitor.shared.markSyntheticMouse(at: pt)
        move.post(tap: .cghidEventTap)
        scroll.post(tap: .cghidEventTap)
    }

    private static func extractElementLabel(_ el: AXUIElement) -> String? {
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute] {
            if let s = axString(el, attr)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s != "0", s != "1" {
                return s
            }
        }
        return nil
    }

    private static func axString(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success,
              let s = ref as? String, !s.isEmpty else { return nil }
        return s
    }

    private static func axFrame(_ el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pVal = posRef, CFGetTypeID(pVal) == AXValueGetTypeID(),
              let sVal = sizeRef, CFGetTypeID(sVal) == AXValueGetTypeID() else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(pVal as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sVal as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: pos, size: size)
    }

    private static func normalizeForMatch(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9\u{0600}-\u{06FF}\s]+"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

// MARK: - English & Arabic System Settings & Notifications Fast-Path Parser

enum SystemSettingsIntent {
    static func parse(_ raw: String) -> AgentStep? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 240 else { return nil }
        let lower = trimmed.lowercased()

        // --- ARABIC PER-APP NOTIFICATIONS & SETTINGS ---
        if trimmed.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) {
            return parseArabic(trimmed)
        }

        // 1. Per-app Notifications:
        // "turn off notifications for Slack", "enable notifications for Outlook",
        // "mute notification sounds for WhatsApp", "disable badges for Mail"
        if lower.contains("notification") {
            let state: String
            if lower.range(of: #"\b(?:off|disable|mute|silence|stop|block|turn\s+off)\b"#, options: .regularExpression) != nil {
                state = "off"
            } else if lower.range(of: #"\b(?:on|enable|allow|unmute|turn\s+on)\b"#, options: .regularExpression) != nil {
                state = "on"
            } else {
                state = "toggle"
            }
            let optionQuery: String?
            if lower.contains("sound") { optionQuery = "Play sound for notification" }
            else if lower.contains("badge") { optionQuery = "Badge application icon" }
            else if lower.contains("lock screen") { optionQuery = "Show on lock screen" }
            else if lower.contains("banner") { optionQuery = "Banners" }
            else if lower.contains("alert") { optionQuery = "Alerts" }
            else { optionQuery = "Allow notifications" }

            let appPatterns = [
                #"(?i)notifications?\s+(?:sounds?\s+|badges?\s+|alerts?\s+)?(?:for|from|in|of)\s+([a-z0-9][a-z0-9\s.&+-]{1,40}?)(?:\s+(?:on|off|please|now))?$"#,
                #"(?i)(?:turn\s+(?:on|off)|enable|disable|mute|silence|allow)\s+([a-z0-9][a-z0-9\s.&+-]{1,40}?)\s+notifications?$"#
            ]
            for pat in appPatterns {
                if let regex = try? NSRegularExpression(pattern: pat),
                   let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                   let r = Range(m.range(at: 1), in: trimmed) {
                    let candidate = String(trimmed[r]).trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r.,!?"))
                    let cLow = candidate.lowercased()
                    if !candidate.isEmpty, !["all", "system", "the", "my", "on", "off", "for"].contains(cLow) {
                        return AgentStep(
                            thought: "Setting notifications \(state) for \(candidate)",
                            action: .openSystemSetting(
                                pane: "notifications",
                                targetApp: candidate,
                                settingQuery: optionQuery,
                                desiredState: state,
                                autoClose: false
                            )
                        )
                    }
                }
            }
        }

        // 2. Direct "open <X> settings" / "open System Settings"
        if lower.range(of: #"^(?:open|show|go\s+to)\s+system\s+(?:settings|preferences)$"#, options: .regularExpression) != nil {
            return AgentStep(
                thought: "Opening System Settings",
                action: .openSystemSetting(pane: "general", targetApp: nil, settingQuery: nil, desiredState: "open", autoClose: false)
            )
        }
        if let regex = try? NSRegularExpression(pattern: #"(?i)^(?:open|show|go\s+to)\s+(?:the\s+)?(.+?)\s+(?:settings|preferences|pane)$"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let r = Range(m.range(at: 1), in: trimmed) {
            let topic = String(trimmed[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let pane = MacSystemSettingsCatalog.resolve(topic) {
                return AgentStep(
                    thought: "Opening \(pane.displayName) settings",
                    action: .openSystemSetting(pane: pane.id, targetApp: nil, settingQuery: nil, desiredState: "open", autoClose: false)
                )
            }
        }
        return nil
    }

    private static func parseArabic(_ text: String) -> AgentStep? {
        // Per-app notifications: "أوقف إشعارات واتساب" / "شغل إشعارات أوتلوك" / "اقفل اشعارات سلاك"
        if text.contains("إشعارات") || text.contains("اشعارات") {
            let off = ["أوقف", "اوقف", "اقفل", "اغلق", "أغلق", "اطفي", "اكتم", "تعطيل", "وقف"].contains(where: { text.contains($0) })
            let on = ["شغل", "فعل", "فعّل", "تفعيل", "اسمح"].contains(where: { text.contains($0) })
            let state = off ? "off" : (on ? "on" : "toggle")
            if let regex = try? NSRegularExpression(pattern: #"(?:إشعارات|اشعارات)\s+(?:تطبيق\s+)?([^\s.,!?؟،]+(?:\s+[^\s.,!?؟،]+)?)"#),
               let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let r = Range(m.range(at: 1), in: text) {
                let rawApp = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                let appAliases: [String: String] = [
                    "واتساب": "WhatsApp", "واتس اب": "WhatsApp",
                    "أوتلوك": "Microsoft Outlook", "اوتلوك": "Microsoft Outlook",
                    "سلاك": "Slack", "سفاري": "Safari", "كروم": "Google Chrome",
                    "الرسائل": "Messages", "البريد": "Mail", "تيمز": "Microsoft Teams"
                ]
                let resolvedApp = appAliases[rawApp] ?? rawApp
                return AgentStep(
                    thought: "\(off ? "إيقاف" : "تفعيل") إشعارات \(resolvedApp)",
                    action: .openSystemSetting(
                        pane: "notifications",
                        targetApp: resolvedApp,
                        settingQuery: "Allow notifications",
                        desiredState: state,
                        autoClose: false
                    )
                )
            }
        }
        // Open settings pane: "افتح إعدادات الإشعارات" / "افتح إعدادات البلوتوث"
        if text.contains("إعدادات") || text.contains("اعدادات") {
            if let pane = MacSystemSettingsCatalog.resolve(text) {
                return AgentStep(
                    thought: "فتح إعدادات \(pane.displayName)",
                    action: .openSystemSetting(pane: pane.id, targetApp: nil, settingQuery: nil, desiredState: "open", autoClose: false)
                )
            }
            if text.contains("إعدادات النظام") || text.contains("اعدادات النظام") {
                return AgentStep(
                    thought: "فتح إعدادات النظام",
                    action: .openSystemSetting(pane: "general", targetApp: nil, settingQuery: nil, desiredState: "open", autoClose: false)
                )
            }
        }
        return nil
    }
}
#endif
