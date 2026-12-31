import AppKit

func floatingWindowProportionalPosition(of topLeft: Point, in workspaceRect: Rect) -> Point {
    Point(
        x: workspaceRect.width == 0 ? 0 : (topLeft.x - workspaceRect.topLeftX) / workspaceRect.width,
        y: workspaceRect.height == 0 ? 0 : (topLeft.y - workspaceRect.topLeftY) / workspaceRect.height,
    )
}

func restoreFloatingWindowTopLeft(
    proportionalPosition: Point,
    in workspaceRect: Rect,
    windowSize: CGSize?
) -> Point {
    let windowSize = windowSize ?? .zero
    var newX = workspaceRect.topLeftX + workspaceRect.width * proportionalPosition.x
    var newY = workspaceRect.topLeftY + workspaceRect.height * proportionalPosition.y

    newX = newX.coerce(in: workspaceRect.minX ... max(workspaceRect.minX, workspaceRect.maxX - windowSize.width))
    newY = newY.coerce(in: workspaceRect.minY ... max(workspaceRect.minY, workspaceRect.maxY - windowSize.height))
    return Point(x: newX, y: newY)
}

/// Fits a floating window into the usable screen area: shrinks it when it's bigger than the area
/// and pulls it back inside when it sticks out (e.g. after unplugging a bigger display).
func clampFloatingWindowRect(_ rect: Rect, into visibleRect: Rect) -> (topLeft: Point, size: CGSize) {
    let width = min(rect.width, visibleRect.width)
    let height = min(rect.height, visibleRect.height)
    let x = rect.minX.coerce(in: visibleRect.minX ... max(visibleRect.minX, visibleRect.maxX - width))
    let y = rect.minY.coerce(in: visibleRect.minY ... max(visibleRect.minY, visibleRect.maxY - height))
    return (Point(x: x, y: y), CGSize(width: width, height: height))
}

extension Window {
    @MainActor
    func refreshLastFloatingSize(from windowRect: Rect?) {
        guard let windowRect else { return }
        lastFloatingSize = windowRect.size
    }
}
