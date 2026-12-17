import Foundation

/// GM drum pitches the Drummer already uses (see `DrumPatterns` / `drummerPerformance`).
/// Kick stays put; the fill speaks on snare and the high → low toms.
private enum DrumFillVoice {
    static let kick = 36
    static let snare = 38
    static let toms = [50, 48, 45]
}

/// An existing hit the fill retunes. Applied with `updateNote` — that call can change
/// pitch, but it cannot invent a second attack.
struct DrumFillEdit: Equatable {
    var noteID: UUID
    var pitch: Int
    var velocity: Int
}

/// A fill attack that isn't already a note. The caller adds it.
struct DrumFillAddition: Equatable {
    var pitch: Int
    var start: TimeInterval
    var duration: TimeInterval
    var velocity: Int
}

/// What to do to the groove after it has been generated. Pure data — no project store.
struct DrumFillPlan: Equatable {
    var edits: [DrumFillEdit] = []
    var additions: [DrumFillAddition] = []
    /// Stacked hits at the same instant. One of them moves; the others come off
    /// so the fill is a line, not a chord. The caller deletes these.
    var removeIDs: [UUID] = []
}

/// Decide which hits on the last beat of every Nth bar move, and to which pitches.
/// `fillEvery` below 2 leaves the groove alone. Kicks stay. The other attacks on that
/// beat become a short tom roll that lands on the snare; a beat with fewer than two
/// of those attacks grows the missing one. Deterministic for a given note list.
func drumFillPlan(notes: [MIDINote], fillEvery: Int, secPerBar: TimeInterval, beatsPerBar: Int) -> DrumFillPlan {
    guard fillEvery >= 2, secPerBar > 0.0001, !notes.isEmpty else { return DrumFillPlan() }
    let beats = max(1, beatsPerBar)
    let beatDur = secPerBar / Double(beats)
    guard beatDur > 0.0001 else { return DrumFillPlan() }

    let lastStart = notes.map(\.start).max() ?? 0
    let bars = max(1, Int(floor(lastStart / secPerBar) + 1))
    var plan = DrumFillPlan()

    for bar in 0..<bars where (bar + 1) % fillEvery == 0 {
        let barStart = Double(bar) * secPerBar
        let beatStart = barStart + secPerBar - beatDur
        let beatEnd = barStart + secPerBar
        let onBeat = notes.filter { $0.start >= beatStart - 1e-4 && $0.start < beatEnd - 1e-4 }
        let inBar = notes.filter { $0.start >= barStart - 1e-4 && $0.start < beatEnd - 1e-4 }
        let peak = onBeat.map(\.velocity).max() ?? inBar.map(\.velocity).max() ?? 96
        let movable = onBeat.filter { $0.pitch != DrumFillVoice.kick }
            .sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                if lhs.pitch != rhs.pitch { return lhs.pitch < rhs.pitch }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        var keepers: [MIDINote] = []
        var index = 0
        while index < movable.count {
            let start = movable[index].start
            var cluster: [MIDINote] = []
            while index < movable.count && abs(movable[index].start - start) < 0.001 {
                cluster.append(movable[index])
                index += 1
            }
            guard let keep = cluster.max(by: drumFillPrefers(_:_:)) else { continue }
            keepers.append(keep)
            for extra in cluster where extra.id != keep.id {
                plan.removeIDs.append(extra.id)
            }
        }

        let hitDur = max(0.04, min(beatDur * 0.42, keepers.map(\.duration).max() ?? beatDur * 0.42))
        if keepers.count >= 2 {
            for (i, note) in keepers.enumerated() {
                let pitch = drumFillPitch(index: i, count: keepers.count)
                let velocity = drumFillVelocity(peak: peak, index: i, count: keepers.count)
                if note.pitch != pitch || note.velocity != velocity {
                    plan.edits.append(DrumFillEdit(noteID: note.id, pitch: pitch, velocity: velocity))
                }
            }
        } else if keepers.count == 1 {
            let note = keepers[0]
            let late = note.start >= beatStart + beatDur * 0.5 - 1e-4
            let pitch = late ? DrumFillVoice.snare : DrumFillVoice.toms[0]
            let velocity = drumFillVelocity(peak: peak, index: late ? 1 : 0, count: 2)
            if note.pitch != pitch || note.velocity != velocity {
                plan.edits.append(DrumFillEdit(noteID: note.id, pitch: pitch, velocity: velocity))
            }
            if late {
                plan.additions.append(DrumFillAddition(
                    pitch: DrumFillVoice.toms[0], start: beatStart, duration: hitDur,
                    velocity: drumFillVelocity(peak: peak, index: 0, count: 2)))
            } else {
                plan.additions.append(DrumFillAddition(
                    pitch: DrumFillVoice.snare, start: beatStart + beatDur * 0.5, duration: hitDur,
                    velocity: drumFillVelocity(peak: peak, index: 1, count: 2)))
            }
        } else {
            plan.additions.append(DrumFillAddition(
                pitch: DrumFillVoice.toms[0], start: beatStart, duration: hitDur,
                velocity: drumFillVelocity(peak: peak, index: 0, count: 2)))
            plan.additions.append(DrumFillAddition(
                pitch: DrumFillVoice.snare, start: beatStart + beatDur * 0.5, duration: hitDur,
                velocity: drumFillVelocity(peak: peak, index: 1, count: 2)))
        }
    }
    return plan
}

/// Last attack is the snare; everything before it walks the toms high → low.
private func drumFillPitch(index: Int, count: Int) -> Int {
    if index >= count - 1 { return DrumFillVoice.snare }
    return DrumFillVoice.toms[min(index, DrumFillVoice.toms.count - 1)]
}

/// A small crescendo up to the beat's own loudest hit, so Intensity still reads.
private func drumFillVelocity(peak: Int, index: Int, count: Int) -> Int {
    let t = count <= 1 ? 1.0 : Double(index) / Double(max(1, count - 1))
    let scaled = Double(min(127, max(1, peak))) * (0.70 + 0.30 * t)
    return min(127, max(1, Int(scaled.rounded())))
}

/// `max(by:)` orders "less than". Louder wins; ties break toward the lower pitch, then id.
private func drumFillPrefers(_ lhs: MIDINote, _ rhs: MIDINote) -> Bool {
    if lhs.velocity != rhs.velocity { return lhs.velocity < rhs.velocity }
    if lhs.pitch != rhs.pitch { return lhs.pitch > rhs.pitch }
    return lhs.id.uuidString > rhs.id.uuidString
}
