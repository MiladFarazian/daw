import Foundation

/// How many quiet off-beat ghosts the Bass Player lays over the part it just wrote.
enum BassGhostAmount: Int, CaseIterable, Identifiable {
    case off, aLittle, aLot

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .off: return "Off"
        case .aLittle: return "A little"
        case .aLot: return "A lot"
        }
    }
}

/// Extra notes for a bass part: short, quiet octave or passing tones on the off-beats.
/// A little is one ghost per bar (a passing tone into the next note, or an octave when
/// the pitch holds). A lot fills every off-beat, alternating the two. Off adds nothing.
/// Skips a pitch that already starts at that time. Velocity stays in 40...60. Pure.
func bassGhostNotes(_ notes: [MIDINote], amount: BassGhostAmount, secPerBar: Double) -> [MIDINote] {
    guard amount != .off, secPerBar > 0, !notes.isEmpty else { return [] }

    // Same four-to-the-bar grid as bassPerformance. Off-beats are the "&" of each quarter.
    let quarters = 4
    let duration = secPerBar / 16 * 0.65
    let sameStart = 1e-3
    let end = notes.map { $0.start + $0.duration }.max() ?? 0
    let bars = max(1, Int(ceil(end / secPerBar - 1e-6)))
    var taken = notes
    var extras: [MIDINote] = []

    func occupied(_ pitch: Int, _ start: TimeInterval) -> Bool {
        taken.contains { $0.pitch == pitch && abs($0.start - start) < sameStart }
    }

    /// Pitch sounding at `time` — the note already in the part, not a ghost we are adding.
    func reference(at time: TimeInterval) -> Int? {
        let sounding = notes.filter { $0.start <= time + 1e-6 && $0.start + $0.duration > time + 1e-6 }
        if let pitch = sounding.map(\.pitch).min() { return pitch }
        let prior = notes.filter { $0.start < time - 1e-6 }
        guard let last = prior.map(\.start).max() else { return nil }
        return prior.filter { abs($0.start - last) < sameStart }.map(\.pitch).min()
    }

    func upcoming(after time: TimeInterval) -> Int? {
        let later = notes.filter { $0.start > time + sameStart }
        guard let next = later.map(\.start).min() else { return nil }
        return later.filter { abs($0.start - next) < sameStart }.map(\.pitch).min()
    }

    func inRange(_ pitch: Int) -> Int? { (0...127).contains(pitch) ? pitch : nil }

    func octave(of pitch: Int) -> Int? {
        if let up = inRange(pitch + 12) { return up }
        return inRange(pitch - 12)
    }

    /// A step between `current` and `next`, or a one-semitone neighbor when the chord holds.
    func passing(from current: Int, toward next: Int) -> Int? {
        let raw: Int
        if next != current {
            let rising = next > current
            let gap = abs(next - current)
            if gap > 1 && gap <= 12 {
                raw = rising ? next - 1 : next + 1
            } else {
                raw = current + (rising ? 1 : -1)
            }
        } else {
            raw = current + 1
        }
        if let pitch = inRange(raw), pitch != current { return pitch }
        if let pitch = inRange(current - 1) { return pitch }
        return inRange(current + 1)
    }

    func choices(root: Int, next: Int, slot: Int) -> [Int] {
        let pass = passing(from: root, toward: next)
        let oct = octave(of: root)
        // A little passes into a moving line, and pops an octave when the pitch holds.
        // A lot alternates: octave on the even off-beats, passing on the odd ones.
        let octaveFirst = amount == .aLittle ? (next == root) : (slot % 2 == 0)
        var ordered: [Int] = []
        let first = octaveFirst ? oct : pass
        let second = octaveFirst ? pass : oct
        if let first, first != root { ordered.append(first) }
        if let second, second != root, second != first { ordered.append(second) }
        return ordered
    }

    func velocity(slot: Int) -> Int {
        let raw = amount == .aLittle ? 46 : [42, 50, 56, 48][slot % 4]
        return min(60, max(40, raw))
    }

    for bar in 0..<bars {
        let barStart = Double(bar) * secPerBar
        let barEnd = barStart + secPerBar
        guard notes.contains(where: { $0.start >= barStart - 1e-6 && $0.start < barEnd - 1e-6 }) else { continue }

        let slots = amount == .aLittle ? [quarters - 1, 1, 2, 0] : Array(0..<quarters)
        let want = amount == .aLittle ? 1 : slots.count
        var placed = 0
        for slot in slots {
            if placed >= want { break }
            let start = barStart + (Double(slot) + 0.5) * secPerBar / Double(quarters)
            guard let root = reference(at: start) else { continue }
            let next = upcoming(after: start) ?? root
            let pitches = choices(root: root, next: next, slot: slot)
            guard let pitch = pitches.first(where: { !occupied($0, start) }) else { continue }
            let ghost = MIDINote(pitch: pitch, start: start, duration: duration, velocity: velocity(slot: slot))
            extras.append(ghost)
            taken.append(ghost)
            placed += 1
        }
    }
    return extras.sorted { $0.start < $1.start }
}
