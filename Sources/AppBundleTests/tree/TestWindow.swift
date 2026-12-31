@testable import AppBundle
import AppKit
import Common
import Testing

final class TestWindow: Window, CustomStringConvertible {
    private var _rect: Rect?
    private var _customTitle: String? = nil
    var isMacosFullscreenForTest = false
    var isMacosMinimizedForTests = false

    @MainActor
    private init(_ id: OpaqueWindowId, _ app: any AbstractApp, _ parent: NonLeafTreeNodeObject, _ adaptiveWeight: CGFloat, _ rect: Rect?, _ title: String? = nil) {
        _rect = rect
        _customTitle = title
        super.init(id: id, app, lastFloatingSize: nil, parent: parent, adaptiveWeight: adaptiveWeight, index: INDEX_BIND_LAST)
    }

    @discardableResult
    @MainActor
    static func new(id: OpaqueWindowId, parent: NonLeafTreeNodeObject, app: any AbstractApp = TestApp.shared, adaptiveWeight: CGFloat = 1, rect: Rect? = nil, title: String? = nil) -> TestWindow {
        let wi = TestWindow(id, app, parent, adaptiveWeight, rect, title)
        (app as? TestApp)?._windows.append(wi)
        return wi
    }

    nonisolated var description: String { "TestWindow(\(windowId))" }

    @MainActor
    override func nativeFocus() {
        appForTests = app
        (app as? TestApp)?.focusedWindow = self
    }

    override func closeAxWindow() {
        unbindFromParent()
    }

    override func getTitle(_ cm: CancellationMode) async throws -> String { _customTitle ?? description }

    @MainActor override func getAxRect(_ cm: CancellationMode) async throws -> Rect? { // todo change to not Optional
        _rect
    }

    @MainActor override func getAxSize(_ cm: CancellationMode) async throws -> CGSize? {
        _rect.map { CGSize(width: $0.width, height: $0.height) }
    }

    override func isMacosFullscreen(_ cm: CancellationMode) async throws -> Bool { isMacosFullscreenForTest }

    override func getMacosWindowNativeState(_ cm: CancellationMode) async throws -> MacosWindowNativeState {
        if isMacosMinimizedForTests { return .nativeMinimized }
        if isMacosFullscreenForTest { return .nativeFullscreen }
        return .normal
    }

    var isHiddenInCornerForTests = false

    override var isHiddenInCorner: Bool { isHiddenInCornerForTests }

    @MainActor
    override func clearHiddenInCornerStateWithoutApplyingFrame() {
        isHiddenInCornerForTests = false
    }

    func setRectForTest(_ rect: Rect) {
        _rect = rect
    }

    @MainActor override func setAxFrame(_ topLeft: Point?, _ size: CGSize?) {
        ScratchpadManager.shared.invalidateBaseline(for: windowId)
        guard let rect = _rect else { return }
        _rect = Rect(
            topLeftX: topLeft?.x ?? rect.topLeftX,
            topLeftY: topLeft?.y ?? rect.topLeftY,
            width: size?.width ?? rect.width,
            height: size?.height ?? rect.height,
        )
    }
}

extension OpaqueWindowId: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: UInt64) { self.init(value) }
}
