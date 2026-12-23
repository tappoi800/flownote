import CoreGraphics

/// Where the pages are in the window: how far out one can zoom, the room above pages shorter
/// than the window, and which part of the window tells the current page.
enum PagePlacement {
    /// The zoom-out limit that never leaves the desk under the last page: all the pages (with the
    /// gaps above, between and under them, `contentHeight` at zoom 1) as high as the visible
    /// height, unless fit width (1) comes first. Notes of many pages have a higher `limit` of
    /// their own (`InkNoteViewController.zoomOutLimit`).
    static func zoomOutLimit(_ limit: CGFloat, visibleHeight: CGFloat, contentHeight: CGFloat) -> CGFloat {
        guard visibleHeight > 0, contentHeight > 0 else { return limit }
        return max(limit, min(visibleHeight / contentHeight, 1))
    }

    /// Pages shorter than the visible height: how far down they are put, to be in the middle of
    /// it. `height`: from where the pages start to the window's bottom; `covered`: how much of
    /// that is under a bar at the top. It goes to 0 smoothly as the pages grow.
    static func shift(contentHeight: CGFloat, height: CGFloat, covered: CGFloat = 0) -> CGFloat {
        let visible = height - covered
        if contentHeight <= visible { return covered + (visible - contentHeight) / 2 }
        return max(0, height - contentHeight)
    }

    /// The part of the visible height (0: its top, 1: its bottom) whose page is the current one:
    /// the middle; near an end where the middle does not reach the end's page (`top`, `bottom`),
    /// nearer that end, all the way at the end itself. `d` of `range` points are scrolled. The
    /// place it looks at only goes down the pages as they are scrolled, so every page has its turn.
    static func look(scrolled d: CGFloat, range: CGFloat, height: CGFloat, top: Bool, bottom: Bool) -> CGFloat {
        let zone = min(height, range / 2)
        guard zone > 0 else { return 0.5 }
        let d = min(max(d, 0), range)
        if top, d < zone { return 0.5 * d / zone }
        if bottom, d > range - zone { return 1 - 0.5 * (range - d) / zone }
        return 0.5
    }
}
