// ladybird-avp: the open tabs, one window each, and the memory guard over them.
//
// Every tab is a window of its own with a view of its own in the engine, and so a WebContent thread of its own, all in
// the app's one process. The process has one memory limit, so a tab in the background can be unloaded: its WebContent
// ends, its window keeps the last frame and the address, and the page loads again when the window is used.

import Foundation
import Observation

/// What a tab's window is opened with, and what SwiftUI keeps to reopen it: an identity, and the page an opener asked
/// for. The address the tab shows later is kept apart (Tabs.saveURL), since a window's value is fixed once it is open.
struct TabID: Codable, Hashable {
    var id = UUID()
    var url: String?
}

@MainActor
@Observable
final class Tabs {
    static let shared = Tabs()

    /// Every open tab, in the order its window opened.
    private(set) var browsers: [Browser] = []

    /// Windows opened by this launch that have not shown up yet, so that a scripted launch can tell them from windows
    /// the system restored from an earlier run.
    @ObservationIgnored private var expectedWindows = 0

    // MARK: Windows

    /// Registers a tab whose window appeared. Answers false for a window a scripted launch does not want: a scripted
    /// session starts from one window, and windows restored from an earlier run would run pages of their own beside
    /// it.
    func add(_ browser: Browser) -> Bool {
        if UIScript.isScripted, !browsers.isEmpty, expectedWindows == 0 {
            UIScript.log("[ui] closing a window restored from an earlier run (\(browser.initialURL))")
            browser.close()
            return false
        }
        expectedWindows = max(0, expectedWindows - (browsers.isEmpty ? 0 : 1))
        browsers.append(browser)
        UIScript.log("[ui] tab \(browser.engine.identifier) open (\(browsers.count) open)")
        startMemoryGuard()
        return true
    }

    func remove(_ browser: Browser) {
        guard let index = browsers.firstIndex(where: { $0 === browser }) else { return }
        browsers.remove(at: index)
        browser.close()
        UIScript.log("[ui] tab \(browser.engine.identifier) closed (\(browsers.count) open)")
    }

    func willOpenWindow() {
        expectedWindows += 1
    }

    /// Whether this launch opened a window that has not shown up yet.
    var isExpectingWindow: Bool { expectedWindows > 0 }

    // MARK: Addresses across launches

    private static func key(of tab: TabID) -> String { "tab.url.\(tab.id.uuidString)" }

    static func savedURL(of tab: TabID) -> String? {
        UserDefaults.standard.string(forKey: key(of: tab))
    }

    static func saveURL(_ url: String, of tab: TabID) {
        guard !url.isEmpty else { return }
        UserDefaults.standard.set(url, forKey: key(of: tab))
    }

    static func forgetSavedURL(of tab: TabID) {
        UserDefaults.standard.removeObject(forKey: key(of: tab))
    }

    // MARK: Memory guard

    /// The footprint past which a background tab is unloaded, in MB. 1.5 GB, well under what an app may use without
    /// the increased memory limit entitlement (com.apple.developer.kernel.increased-memory-limit), which the team's
    /// wildcard profile cannot carry: the page views cost 35 to 150 MB each (DEVLOG), so this leaves room for about ten
    /// tabs before the first is unloaded, while the headroom the system reports is checked as well, for a device whose
    /// limit is lower than assumed. A launch may set another (LADYBIRD_AVP_MEMORY_LIMIT_MB), as the tests do.
    var limitMegabytes: Double = {
        if let value = ProcessInfo.processInfo.environment["LADYBIRD_AVP_MEMORY_LIMIT_MB"].flatMap(Double.init), value > 0 {
            return value
        }
        return 1536
    }()

    /// Below this much headroom, as os_proc_available_memory reports it (0 where there is no limit, as in the
    /// simulator), a background tab is unloaded whatever the footprint.
    let minimumHeadroomMegabytes = 512.0

    @ObservationIgnored private var guardTask: Task<Void, Never>?

    private func startMemoryGuard() {
        guard guardTask == nil else { return }
        guardTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                self?.checkMemory()
            }
        }
    }

    /// Unloads the least recently used tab other than the one in use, if the app is over its budget. Answers the tab it
    /// unloaded.
    @discardableResult
    func checkMemory() -> Browser? {
        let footprint = LBEngine.footprintMegabytes
        let headroom = LBEngine.availableMemoryMegabytes
        let isShort = footprint > limitMegabytes || (headroom > 0 && headroom < minimumHeadroomMegabytes)
        guard isShort else { return nil }
        let newest = browsers.max(by: { $0.lastUsed < $1.lastUsed })
        let candidates = browsers.filter { $0 !== newest && $0.engine.isStarted && !$0.isUnloaded }
        guard let victim = candidates.min(by: { $0.lastUsed < $1.lastUsed }) else { return nil }
        UIScript.log(String(format: "[ui] memory guard: footprint %.0f MB, limit %.0f MB, headroom %.0f MB; unloading tab %ld (%@)",
                            footprint, limitMegabytes, headroom, victim.engine.identifier, victim.url))
        victim.unload()
        return victim
    }
}
