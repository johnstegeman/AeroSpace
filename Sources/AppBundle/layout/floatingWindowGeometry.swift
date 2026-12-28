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

extension Window {
    @MainActor
    func refreshLastFloatingSize(from windowRect: Rect?) {
        guard let windowRect else { return }
        lastFloatingSize = windowRect.size
    }
}
