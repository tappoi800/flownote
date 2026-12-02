import Foundation

/// A stroke just written stays on screen until it is in the GPU buffer as committed ink: after
/// the pen lifts, it is drawn directly (as the stroke being written is) for as long as its
/// committed copy has not been put on the GPU, whatever else starts meanwhile (the next stroke,
/// a page arriving), so no frame is without it. A stroke dropped on purpose (a scribble that
/// erased, a cancel: `retired`) or that has left the note (erased, undone) stops being drawn
/// in the frame that learns it.
///
/// Render thread only (`NoteRenderer`); a value of its own so the rule can be tested frame by
/// frame.
struct LiveHold {
    private final class Written {
        let id: ObjectIdentifier
        var last: RenderStroke
        var frames: Int
        init(id: ObjectIdentifier, last: RenderStroke, frames: Int) {
            self.id = id
            self.last = last
            self.frames = frames
        }
    }

    /// Strokes written lately (the last 16), newest last.
    private var written: [Written] = []
    /// What was drawn directly last frame.
    private(set) var held: [RenderStroke] = []

    /// Strokes written lately: they go to the GPU before anything else waiting.
    var recent: Set<ObjectIdentifier> { Set(written.map(\.id)) }

    /// The strokes to draw directly this frame (besides the live one), and whether what is drawn
    /// that way differs from last frame, so the frame must be drawn (also when a stroke stops
    /// being drawn this way: the last frame drawn still shows it).
    mutating func update(live: RenderStroke?, strokes: [RenderStroke], retired: ObjectIdentifier?,
                         isOnGPU: (ObjectIdentifier) -> Bool) -> (held: [RenderStroke], redraw: Bool) {
        if let live, written.last?.id != live.id {
            written.append(Written(id: live.id, last: live, frames: 0))
            if written.count > 16 { written.removeFirst() }
        }
        let liveID = live?.id
        var extras: [RenderStroke] = []
        var gone: Set<ObjectIdentifier> = []
        written.removeAll { item in
            if item.id == liveID { return false }
            item.frames += 1
            // Dropped on purpose, on the GPU now, or (safety) gone for long.
            if retired == item.id || isOnGPU(item.id) || item.frames > 120 {
                if retired == item.id { gone.insert(item.id) }
                return true
            }
            // Its committed copy (the final shape, without predicted points) when it has arrived:
            // a stroke just written is near the end of the list.
            if let committed = strokes.last(where: { $0.id == item.id }) {
                extras.append(committed)
            } else if item.frames <= 2 {
                extras.append(item.last)  // ended, its committed copy not handed over yet
            } else {
                gone.insert(item.id)
                return true  // erased or undone since
            }
            return false
        }
        if let live, !written.isEmpty { written[written.count - 1].last = live }
        let before = held.map(\.id)
        held = extras
        // A stroke still on the GPU or not yet there is drawn either way; one that left must be
        // taken off the screen: draw again.
        return (extras, !extras.isEmpty || before != extras.map(\.id) || !gone.isEmpty)
    }
}
