import Foundation

/// How one clip should move after a ripple delete. `index` addresses the
/// `clipStarts` array passed to `rippleShifts`. `delta` is seconds added to
/// that clip's start — negative, so the clip moves earlier.
struct RippleShift {
    var index: Int
    var delta: TimeInterval
}

/// Which clips slide, and by how much, once the interval
/// `[removedStart, removedStart + removedDuration)` is taken off the timeline.
///
/// A clip moves when it begins at or after the end of that interval. Each of
/// those clips shifts earlier by `removedDuration`, so the gap closes and the
/// spacing after the gap stays the same. Clips that start earlier — including
/// the one that occupied the interval, and any clip stacked on its start —
/// stay put. A duration that does not advance time closes nothing.
func rippleShifts(clipStarts: [TimeInterval],
                  removedStart: TimeInterval,
                  removedDuration: TimeInterval) -> [RippleShift] {
    let removedEnd = removedStart + removedDuration
    guard removedEnd > removedStart else { return [] }
    var shifts: [RippleShift] = []
    for (index, start) in clipStarts.enumerated() {
        if start >= removedEnd {
            shifts.append(RippleShift(index: index, delta: -removedDuration))
        }
    }
    return shifts
}
