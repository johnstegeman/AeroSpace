@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor struct ScratchpadStoreTest {
    @Test func parsesScratchpadAppsConfig() {
        let cfg = parseConfig("[scratchpad]\napps = ['com.tinyspeck.slackmacgap', 'com.granola.app']\n").config
        #expect(cfg.scratchpad.appIds == ["com.tinyspeck.slackmacgap", "com.granola.app"])
    }
    @Test func setupKeyUsesWholeMonitorSetOrderIndependently() {
        let a = FakeMonitor.ultrawide
        let b = FakeMonitor(width: 1920, height: 1080, name: "Laptop")
        #expect(ScratchpadStore.setupKey(monitors: [a]) != ScratchpadStore.setupKey(monitors: [a, b]))
        #expect(ScratchpadStore.setupKey(monitors: [a, b]) == ScratchpadStore.setupKey(monitors: [b, a]))
    }
    @Test func rememberKeepsSetupsSeparate() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scratchpad-store-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ScratchpadStore(storageURL: url)
        let ultra = FakeMonitor.ultrawide, laptop = FakeMonitor.standard
        let uk = ScratchpadStore.setupKey(monitors: [ultra]), lk = ScratchpadStore.setupKey(monitors: [laptop])
        let rU = Rect(topLeftX: 100, topLeftY: 50, width: 900, height: 700)
        let rL = Rect(topLeftX: 10, topLeftY: 20, width: 800, height: 600)
        store.remember(rU, bundleId: "com.tinyspeck.slackmacgap", monitor: ultra, setupKey: uk)
        store.remember(rL, bundleId: "com.tinyspeck.slackmacgap", monitor: laptop, setupKey: lk)
        #expect(store.saved(bundleId: "com.tinyspeck.slackmacgap", setupKey: uk, monitorTopLeft: ultra.rect.topLeftCorner)?.rect == rU)
        #expect(store.saved(bundleId: "com.tinyspeck.slackmacgap", setupKey: lk, monitorTopLeft: laptop.rect.topLeftCorner)?.rect == rL)
        let secondMonitor = FakeMonitor(width: 1920, height: 1080, topLeftX: 3440, name: "Second")
        let rU2 = Rect(topLeftX: 3500, topLeftY: 100, width: 500, height: 400)
        store.remember(rU2, bundleId: "com.tinyspeck.slackmacgap", monitor: secondMonitor, setupKey: uk)
        #expect(store.fallback(bundleId: "com.tinyspeck.slackmacgap", setupKey: uk, excludingMonitorTopLeft: ultra.rect.topLeftCorner)?.rect == rU2)
        #expect(store.fallback(bundleId: "com.tinyspeck.slackmacgap", setupKey: "unknown-setup", excludingMonitorTopLeft: Point.zero)?.rect == rU2)
    }
    @Test func defaultStorageURLIsInApplicationSupport() {
        let url = ScratchpadStore.shared.storageURL
        #expect(url.lastPathComponent == "scratchpad.json")
        #expect(url.deletingLastPathComponent().lastPathComponent == "AeroSpace")
        #expect(url.path.contains("Application Support"))
    }
    @Test func savedPositionCarriesMonitorGeometryAndSurvivesReload() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scratchpad-store-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let ultra = FakeMonitor.ultrawide
        let uk = ScratchpadStore.setupKey(monitors: [ultra])
        let rU = Rect(topLeftX: 100, topLeftY: 50, width: 900, height: 700)
        ScratchpadStore(storageURL: url).remember(rU, bundleId: "com.granola.app", monitor: ultra, setupKey: uk)
        let saved = ScratchpadStore(storageURL: url).saved(bundleId: "com.granola.app", setupKey: uk, monitorTopLeft: ultra.rect.topLeftCorner)
        #expect(saved?.rect == rU)
        #expect(saved?.monitorTopLeft == ultra.rect.topLeftCorner)
        #expect(saved?.monitorWidth == ultra.rect.width)
        #expect(saved?.monitorHeight == ultra.rect.height)
        // The excluded monitor's own entry is never returned by fallback
        #expect(ScratchpadStore(storageURL: url).fallback(bundleId: "com.granola.app", setupKey: uk, excludingMonitorTopLeft: ultra.rect.topLeftCorner) == nil)
        #expect(ScratchpadStore(storageURL: url).fallback(bundleId: "com.granola.app", setupKey: uk, excludingMonitorTopLeft: Point(x: 9, y: 9))?.rect == rU)
    }
    @Test func fallbackCarriesOverFromAnotherSetupEvenAtSameMonitorOrigin() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scratchpad-store-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ScratchpadStore(storageURL: url)
        let laptop = FakeMonitor.standard
        let ultra = FakeMonitor.ultrawide
        let laptopKey = ScratchpadStore.setupKey(monitors: [laptop])
        let ultraKey = ScratchpadStore.setupKey(monitors: [ultra])
        let rL = Rect(topLeftX: 10, topLeftY: 20, width: 800, height: 600)
        store.remember(rL, bundleId: "com.granola.app", monitor: laptop, setupKey: laptopKey)
        // Both setups have a primary display at (0,0): the other setup's entry must still carry over
        #expect(store.fallback(bundleId: "com.granola.app", setupKey: ultraKey, excludingMonitorTopLeft: Point.zero)?.rect == rL)
        // The same-setup branch still excludes the focused monitor's own entry
        #expect(store.fallback(bundleId: "com.granola.app", setupKey: laptopKey, excludingMonitorTopLeft: Point.zero) == nil)
    }
    @Test func deferredSaveCoalescesUntilFlush() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scratchpad-store-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ScratchpadStore(storageURL: url)
        let ultra = FakeMonitor.ultrawide
        let uk = ScratchpadStore.setupKey(monitors: [ultra])
        let r1 = Rect(topLeftX: 100, topLeftY: 50, width: 900, height: 700)
        let r2 = Rect(topLeftX: 200, topLeftY: 80, width: 900, height: 700)
        store.isSaveDeferred = true
        store.remember(r1, bundleId: "com.granola.app", monitor: ultra, setupKey: uk)
        // In-memory data is updated immediately, but nothing is written to disk yet.
        #expect(store.saved(bundleId: "com.granola.app", setupKey: uk, monitorTopLeft: ultra.rect.topLeftCorner)?.rect == r1)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        store.remember(r2, bundleId: "com.granola.app", monitor: ultra, setupKey: uk)
        store.isSaveDeferred = false
        store.flush()
        #expect(ScratchpadStore(storageURL: url).saved(bundleId: "com.granola.app", setupKey: uk, monitorTopLeft: ultra.rect.topLeftCorner)?.rect == r2)
    }
}
