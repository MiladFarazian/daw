import Foundation

/// Reshape a melody that is already on the track. Pure: no project, no playback.
/// Range pulls pitches toward the median; Space chooses which short notes to drop.
enum MelodyShape {

    /// Semitones to move each pitch toward the median.
    /// `range` is 0 (narrow) … 1 (wide). The wide third leaves every pitch where it is;
    /// the middle third pulls by one semitone; the narrow third pulls by two.
    static func pullSteps(range: Double) -> Int {
        let t = range.isFinite ? min(1, max(0, range)) : 1
        if t >= 2.0 / 3.0 { return 0 }
        if t >= 1.0 / 3.0 { return 1 }
        return 2
    }

    /// Median of `pitches`, or nil when there are none. An even count rounds the two
    /// middle pitches to the nearest semitone, halfway cases rounding up.
    static func medianPitch(_ pitches: [Int]) -> Int? {
        guard !pitches.isEmpty else { return nil }
        let sorted = pitches.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[mid] }
        return (sorted[mid - 1] + sorted[mid] + 1) / 2
    }

    /// Move `pitch` toward `median` by at most `steps` semitones. Never crosses the median,
    /// and stays inside 0…127. Zero steps leaves the pitch alone.
    static func pulled(_ pitch: Int, toward median: Int, steps: Int) -> Int {
        let steps = max(0, steps)
        guard steps > 0, pitch != median else { return min(127, max(0, pitch)) }
        let delta = pitch - median
        let move = min(abs(delta), steps)
        let next = delta > 0 ? pitch - move : pitch + move
        return min(127, max(0, next))
    }

    /// Pitches after a Range pass. The wide end of `range` returns them unchanged.
    /// Narrow pulls each one toward the median by a step or two.
    static func shapedPitches(_ pitches: [Int], range: Double) -> [Int] {
        guard let median = medianPitch(pitches) else { return [] }
        let steps = pullSteps(range: range)
        return pitches.map { pulled($0, toward: median, steps: steps) }
    }

    /// Short notes to delete so the line breathes: duration under half a beat,
    /// in time order, dropping the 2nd, 4th, 6th… and keeping the others.
    /// A stamped `durationBeats` (>= 0) is the musical length; otherwise `duration`
    /// is compared with `secondsPerBeat`.
    static func notesToDrop(_ notes: [MIDINote], secondsPerBeat: Double) -> [MIDINote] {
        let shorts = notes.enumerated()
            .filter { isShort($0.element, secondsPerBeat: secondsPerBeat) }
            .sorted { a, b in
                if a.element.start != b.element.start { return a.element.start < b.element.start }
                return a.offset < b.offset
            }
        return shorts.enumerated().compactMap { index, pair in index % 2 == 1 ? pair.element : nil }
    }

    /// Under half a beat. A note of exactly half a beat stays.
    private static func isShort(_ note: MIDINote, secondsPerBeat: Double) -> Bool {
        if note.durationBeats >= 0 { return note.durationBeats < 0.5 }
        guard secondsPerBeat > 0 else { return false }
        return note.duration < secondsPerBeat * 0.5
    }
}
