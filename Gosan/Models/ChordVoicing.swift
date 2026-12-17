import Foundation

/// Revoice each block chord into the inversion whose top note sits closest to the
/// previous chord's top note. Notes that share a start are one chord — the same
/// stacking `chordProgression` writes. Those chords end before the next bar, so the
/// groups match what `chordTonesPerBar` reads as one set of pitch classes per bar.
/// Sharing a start is a partition: each note belongs to one onset and gets one pitch.
///
/// Each voice moves by at most an octave (an inversion, or the same shape one
/// octave over) and the chord stays no wider than it already was, or one octave,
/// whichever is larger. The first chord is the anchor. Duration and velocity are
/// carried so each result lines up with the note the caller passed; voicing uses
/// pitch and start. Returns one pitch per input note, in the same order. Pure.
func voiceLead(_ notes: [(pitch: Int, start: TimeInterval, duration: TimeInterval, velocity: Int)]) -> [Int] {
    guard !notes.isEmpty else { return [] }
    var pitches = notes.map(\.pitch)
    let order = notes.indices.sorted { notes[$0].start < notes[$1].start }

    // Compare with the group's first onset so a slow drift can't chain a line into one chord.
    var groups: [[Int]] = []
    let sharedStart = 1e-3
    for index in order {
        if let first = groups.last?.first, abs(notes[index].start - notes[first].start) < sharedStart {
            groups[groups.count - 1].append(index)
        } else {
            groups.append([index])
        }
    }

    var previous: [Int]?
    for group in groups where group.count >= 2 {
        let current = group.map { pitches[$0] }
        let chosen: [Int]
        if let previous {
            chosen = bestInversion(current, previous: previous)
        } else {
            chosen = current
        }
        for (offset, index) in group.enumerated() { pitches[index] = chosen[offset] }
        previous = chosen
    }
    return pitches
}

/// Picks the placement whose highest note is nearest `previous`'s top. Each voice may
/// sit an octave lower, where it is, or an octave higher — an inversion, or the same
/// shape in the next octave — and the chord is not allowed to spread wider than an octave
/// unless it was already wider. Huge onset clusters fall back to rotating the outer voices.
private func bestInversion(_ pitches: [Int], previous: [Int]) -> [Int] {
    let options = pitches.count <= 8
        ? octavePlacements(of: pitches)
        : inversions(of: pitches).filter { legal($0, original: pitches) }
    return options.min { better($0, than: $1, original: pitches, previous: previous) } ?? pitches
}

/// Every in-range way to move each voice by at most an octave. `legal` drops the ones
/// that open the chord up. The unmoved voicing is included, so a chord can stay put.
private func octavePlacements(of pitches: [Int]) -> [[Int]] {
    let n = pitches.count
    guard n >= 2, n <= 8 else { return [pitches] }
    var placed = pitches
    var options: [[Int]] = []
    func walk(_ index: Int) {
        if index == n {
            if legal(placed, original: pitches) { options.append(placed) }
            return
        }
        let original = pitches[index]
        for delta in [-12, 0, 12] {
            let moved = original + delta
            guard (0...127).contains(moved) else { continue }
            placed[index] = moved
            walk(index + 1)
        }
    }
    walk(0)
    return options
}

private func inversions(of pitches: [Int]) -> [[Int]] {
    guard pitches.count >= 2 else { return [pitches] }
    let ranked = pitches.indices.sorted { lhs, rhs in
        pitches[lhs] == pitches[rhs] ? lhs < rhs : pitches[lhs] < pitches[rhs]
    }
    var options = [pitches]
    for k in 1..<pitches.count {
        if let raised = shift(pitches, at: Array(ranked.prefix(k)), by: 12) { options.append(raised) }
        if let lowered = shift(pitches, at: Array(ranked.suffix(k)), by: -12) { options.append(lowered) }
    }
    return options
}

private func shift(_ pitches: [Int], at indices: [Int], by delta: Int) -> [Int]? {
    guard abs(delta) <= 12 else { return nil }
    var next = pitches
    for index in indices {
        let moved = pitches[index] + delta
        guard (0...127).contains(moved) else { return nil }
        next[index] = moved
    }
    return next
}

/// An inversion stays in range: no voice leaps more than an octave, and the chord
/// doesn't spread wider than an octave unless it was already wider.
private func legal(_ pitches: [Int], original: [Int]) -> Bool {
    guard pitches.count == original.count,
          let hi = pitches.max(), let lo = pitches.min(),
          let ohi = original.max(), let olo = original.min() else { return false }
    if hi - lo > max(ohi - olo, 12) { return false }
    return zip(pitches, original).allSatisfy { abs($0 - $1) <= 12 && (0...127).contains($0) }
}

/// Prefer a smaller top-note jump, then less motion, then a voicing nearer the previous chord.
private func better(_ lhs: [Int], than rhs: [Int], original: [Int], previous: [Int]) -> Bool {
    let prevTop = previous.max() ?? 0
    let lJump = abs((lhs.max() ?? 0) - prevTop)
    let rJump = abs((rhs.max() ?? 0) - prevTop)
    if lJump != rJump { return lJump < rJump }
    let lMotion = zip(lhs, original).reduce(0) { $0 + abs($1.0 - $1.1) }
    let rMotion = zip(rhs, original).reduce(0) { $0 + abs($1.0 - $1.1) }
    if lMotion != rMotion { return lMotion < rMotion }
    return voiceDistance(lhs, previous) < voiceDistance(rhs, previous)
}

private func voiceDistance(_ pitches: [Int], _ previous: [Int]) -> Int {
    let a = pitches.sorted(), b = previous.sorted()
    if a.count == b.count { return zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } }
    return a.reduce(0) { sum, pitch in sum + (b.map { abs($0 - pitch) }.min() ?? 0) }
}
