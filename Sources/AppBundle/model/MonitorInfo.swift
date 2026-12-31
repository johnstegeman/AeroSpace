import AppKit
import Common

private struct MonitorInfoImpl {
    let monitorAppKitNsScreenScreensId: Int
    let name: String
    let rect: Rect
    let visibleRect: Rect
    let isMain: Bool
}

extension MonitorInfoImpl: MonitorInfo {
    var height: CGFloat { rect.height }
    var width: CGFloat { rect.width }
}

/// Use it instead of NSScreen because it can be mocked in tests
protocol MonitorInfo: AeroAny {
    /// The index in NSScreen.screens array. 1-based index
    var monitorAppKitNsScreenScreensId: Int { get }
    var name: String { get }
    var rect: Rect { get }
    var visibleRect: Rect { get }
    var width: CGFloat { get }
    var height: CGFloat { get }
    var isMain: Bool { get }
}

final class LazyMonitorInfo: MonitorInfo {
    private let screen: NSScreen
    let monitorAppKitNsScreenScreensId: Int
    let name: String
    let width: CGFloat
    let height: CGFloat
    let isMain: Bool
    private var _rect: Rect?
    private var _visibleRect: Rect?

    init(monitorAppKitNsScreenScreensId: Int, isMain: Bool, _ screen: NSScreen) {
        self.monitorAppKitNsScreenScreensId = monitorAppKitNsScreenScreensId
        self.name = screen.localizedName
        self.width = screen.frame.width // Don't call rect because it would cause recursion during mainMonitor init
        self.height = screen.frame.height // Don't call rect because it would cause recursion during mainMonitor init
        self.screen = screen
        self.isMain = isMain
    }

    var rect: Rect {
        _rect ?? screen.rect.also { _rect = $0 }
    }

    var visibleRect: Rect {
        _visibleRect ?? screen.visibleRect.also { _visibleRect = $0 }
    }
}

// Note to myself: Don't use NSScreen.main, it's garbage
// 1. The name is misleading, it's supposed to be called "focusedScreen"
// 2. It's inaccurate because NSScreen.main doesn't work correctly from NSWorkspace.didActivateApplicationNotification &
//    kAXFocusedWindowChangedNotification callbacks.
extension NSScreen {
    fileprivate func toMonitorInfo(monitorAppKitNsScreenScreensId: Int) -> MonitorInfo {
        MonitorInfoImpl(
            monitorAppKitNsScreenScreensId: monitorAppKitNsScreenScreensId,
            name: localizedName,
            rect: rect,
            visibleRect: visibleRect,
            isMain: isMainScreen,
        )
    }

    fileprivate var isMainScreen: Bool {
        frame.minX == 0 && frame.minY == 0
    }

    /// The property is a replacement for Apple's crazy ``frame``
    ///
    /// - For ``MacWindow.topLeftCorner``, (0, 0) is main screen top left corner, and positive y-axis goes down.
    /// - For ``frame``, (0, 0) is main screen bottom left corner, and positive y-axis goes up (which is crazy).
    ///
    /// The property "normalizes" ``frame``
    fileprivate var rect: Rect { frame.withYAxisFlipped }

    /// Same as ``rect`` but for ``visibleFrame``
    fileprivate var visibleRect: Rect { visibleFrame.withYAxisFlipped }
}

private let testMonitorInfoRect = Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080)
private let testMonitorInfo = MonitorInfoImpl(
    monitorAppKitNsScreenScreensId: 1,
    name: "Test Monitor",
    rect: testMonitorInfoRect,
    visibleRect: testMonitorInfoRect,
    isMain: true,
)

nonisolated(unsafe) var testMonitorInfosOverride: [MonitorInfo]? = nil

var mainMonitorInfo: MonitorInfo {
    if isUnitTest { return unsafe testMonitorInfosOverride?.first ?? testMonitorInfo }
    let screens = NSScreen.screens
    // Fallback: If main screen can't be found (e.g., during display reconfiguration),
    // return screens.first or testMonitor to avoid crash
    let screen = screens.withIndex.singleOrNil(where: \.value.isMainScreen) ?? screens.first.map { (0, $0) }
    guard let screen else { return testMonitorInfo }
    return LazyMonitorInfo(monitorAppKitNsScreenScreensId: screen.index + 1, isMain: true, screen.value)
}

var globalUnsortedMonitorInfos: [MonitorInfo] {
    if isUnitTest { return unsafe (testMonitorInfosOverride ?? [testMonitorInfo]) }
    return monitorGeometriesWithOverride(appKit: currentScreenGeometries()).map(\.monitorInfo)
}

var globalSortedMonitorInfos: [MonitorInfo] {
    globalUnsortedMonitorInfos.sortedBy([\.rect.minX, \.rect.minY])
}

/// A snapshot of the screens as seen by a *fresh* process.
///
/// AppKit keeps `NSScreen` values cached inside a long-living process and only refreshes them when
/// the display configuration changes. After a display is unplugged, macOS moves the Dock to the
/// remaining screen seconds later without announcing a new configuration, so the running app keeps
/// the usable area from before the Dock moved (windows stay too tall and end up behind the Dock).
/// A process started at that moment reads the current values.
struct ScreenGeometry: Codable, Equatable {
    var name: String
    var monitorId: Int
    var isMain: Bool
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var visibleX: Double
    var visibleY: Double
    var visibleWidth: Double
    var visibleHeight: Double

    var monitorInfo: MonitorInfo {
        MonitorInfoImpl(
            monitorAppKitNsScreenScreensId: monitorId,
            name: name,
            rect: Rect(topLeftX: x, topLeftY: y, width: width, height: height),
            visibleRect: Rect(topLeftX: visibleX, topLeftY: visibleY, width: visibleWidth, height: visibleHeight),
            isMain: isMain,
        )
    }
}

struct ScreenGeometryOverride {
    /// What the app decided to use (the reading of a freshly started process)
    let geometries: [ScreenGeometry]
    /// AppKit's own reading of the screens at the moment the override was taken
    let appKitGeometries: [ScreenGeometry]
}

nonisolated(unsafe) var screenGeometryOverride: ScreenGeometryOverride? = nil

/// While AppKit's own screen readings haven't changed since the override was taken, the override
/// (the fresh-process reading) wins. As soon as AppKit's reading changes — it caught up, or the
/// screens changed again — the override is obsolete and must not hide the new state.
func monitorGeometriesWithOverride(appKit: [ScreenGeometry]) -> [ScreenGeometry] {
    guard let override = unsafe screenGeometryOverride else { return appKit }
    if appKit == override.appKitGeometries { return override.geometries }
    unsafe screenGeometryOverride = nil
    return appKit
}

func currentScreenGeometries() -> [ScreenGeometry] {
    NSScreen.screens.enumerated().map { index, screen in
        let rect = screen.rect
        let visible = screen.visibleRect
        return ScreenGeometry(
            name: screen.localizedName,
            monitorId: index + 1,
            isMain: screen.isMainScreen,
            x: rect.topLeftX,
            y: rect.topLeftY,
            width: rect.width,
            height: rect.height,
            visibleX: visible.topLeftX,
            visibleY: visible.topLeftY,
            visibleWidth: visible.width,
            visibleHeight: visible.height,
        )
    }
}

/// `AeroSpace --dump-screen-geometry` prints the screens of this (fresh) process and exits
@MainActor public func dumpScreenGeometriesIfRequested() {
    guard CommandLine.arguments.contains("--dump-screen-geometry") else { return }
    unsafe _isUnitTest = false
    if let data = try? JSONEncoder().encode(currentScreenGeometries()) {
        FileHandle.standardOutput.write(data)
    }
    exit(0)
}

private final class ScreenGeometryHelperProcess: @unchecked Sendable {
    private let process = Process()
    private let pipe = Pipe()

    init(executable: URL) {
        process.executableURL = executable
        process.arguments = ["--dump-screen-geometry"]
        process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
    }

    /// Blocking. Call it off the main actor.
    func runAndRead() -> [ScreenGeometry]? {
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return try? JSONDecoder().decode([ScreenGeometry].self, from: data)
    }

    func terminate() {
        guard process.isRunning else { return }
        process.terminate()
        Thread.sleep(forTimeInterval: 0.2)
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }
}

/// Reads the screens in a freshly started process. Runs off the main actor and gives up after
/// `timeout` (killing the child), so a stuck helper cannot freeze the window manager.
func readScreenGeometriesFromFreshProcess(timeout: Duration = .seconds(1)) async -> [ScreenGeometry]? {
    guard let executable = Bundle.main.executableURL else { return nil }
    let helper = ScreenGeometryHelperProcess(executable: executable)
    let readTask = Task.detached(priority: .userInitiated) { helper.runAndRead() }
    let timeoutTask = Task.detached {
        do { try await Task.sleep(for: timeout) } catch { return } // cancelled: the helper finished in time
        helper.terminate()
    }
    let result = await readTask.value
    timeoutTask.cancel()
    return result
}
