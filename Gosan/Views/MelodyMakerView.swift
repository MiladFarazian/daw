import SwiftUI

/// The Melody Maker: writes a singable topline over the chords already in your project.
/// Dial density and motion, hit New Melody until one sticks, then narrow the range or
/// space the line — no note-writing required.
struct MelodyMakerView: View {
    @EnvironmentObject var project: ProjectStore
    @Environment(\.dismiss) private var dismiss
    let trackID: UUID

    /// 0 pulls pitches toward the median; 1 leaves the line that was generated.
    @State private var range: Double = 1
    /// Pitch of each note before Range moved it, so Wide can put that pitch back.
    @State private var pitchBaseline: [UUID: Int] = [:]

    private var track: Track? { project.tracks.first { $0.id == trackID } }
    private var sources: [Track] { project.chordSources(excluding: trackID) }

    /// New line from the generator. When the notes are actually replaced, Range starts wide
    /// again against those new pitches.
    private func regen() {
        let previous = track?.notes.map(\.id) ?? []
        if let t = track { project.applyMelody(on: t) }
        let written = track?.notes.map(\.id) ?? []
        guard written != previous else { return }
        range = 1
        pitchBaseline = [:]
        captureBaseline()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Melody Maker — \(track?.name ?? "")", systemImage: "music.note").font(.headline)
                Spacer()
                Text("follows your chords").font(.caption).foregroundStyle(.secondary)
            }

            if sources.isEmpty {
                Label("Add an instrument track with chords first — the melody sits over it.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                Picker("Follow", selection: Binding(
                    get: { project.melodyFollowID ?? sources.first?.id },
                    set: { project.melodyFollowID = $0 })) {
                    ForEach(sources) { Text($0.name).tag(Optional($0.id)) }
                }
                .fixedSize()
                .onChange(of: project.melodyFollowID) { _ in regen() }

                knob("Density", low: "held", high: "busy", value: $project.melodySettings.density)
                knob("Motion", low: "smooth", high: "leapy", value: $project.melodySettings.motion)

                Stepper("Register: octave \(project.melodySettings.register)",
                        value: $project.melodySettings.register, in: 4...6)
                    .fixedSize()
                    .onChange(of: project.melodySettings.register) { _ in regen() }

                Text("Shape the line")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.top, 2)
                rangeKnob()
                VStack(alignment: .leading, spacing: 2) {
                    Button { spaceLine() } label: { Label("Space", systemImage: "arrow.left.and.right") }
                        .disabled(!canSpace)
                    Text("drops every other short note")
                        .font(.system(size: 9)).foregroundStyle(.tertiary)
                }

                MelodyPreview(notes: track?.notes ?? [], secPerBar: secPerBar, register: project.melodySettings.register)
                    .frame(height: 64)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.06)))
            }

            HStack(spacing: 10) {
                Button { regen() } label: { Label("New Melody", systemImage: "dice") }
                    .disabled(sources.isEmpty)
                Button { project.togglePlay() } label: {
                    Label(project.isPlaying ? "Stop" : "Play",
                          systemImage: project.isPlaying ? "stop.fill" : "play.fill")
                }
                .disabled(sources.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { captureBaseline() }
    }

    private var secPerBar: Double { Double(project.beatsPerBar) * 60.0 / max(1, project.tempo) }
    private var secondsPerBeat: Double { 60.0 / max(1, project.tempo) }

    private var canSpace: Bool {
        guard let notes = track?.notes, !notes.isEmpty else { return false }
        return !MelodyShape.notesToDrop(notes, secondsPerBeat: secondsPerBeat).isEmpty
    }

    private var rangeReadout: String {
        switch MelodyShape.pullSteps(range: range) {
        case 0: return "wide"
        case 1: return "1 step"
        default: return "2 steps"
        }
    }

    /// Remember pitches Range has not rewritten yet. Later calls keep those, and pick up
    /// notes that showed up since (a fresh melody), dropping ids that are gone.
    private func captureBaseline() {
        guard let notes = track?.notes else { return }
        let live = Set(notes.map(\.id))
        pitchBaseline = pitchBaseline.filter { live.contains($0.key) }
        for note in notes where pitchBaseline[note.id] == nil {
            pitchBaseline[note.id] = note.pitch
        }
    }

    /// Pull the notes already on the track toward their median. Wide writes the baseline back.
    private func applyRange() {
        guard let t = track, !t.notes.isEmpty else { return }
        captureBaseline()
        let notes = t.notes
        let bases = notes.map { pitchBaseline[$0.id] ?? $0.pitch }
        let shaped = MelodyShape.shapedPitches(bases, range: range)
        project.perform {
            for (note, pitch) in zip(notes, shaped) where note.pitch != pitch {
                self.project.updateNote(note, on: t) { $0.pitch = pitch }
            }
        }
    }

    /// Drop every other short note through the existing delete, so the line breathes.
    private func spaceLine() {
        guard let t = track else { return }
        let drop = MelodyShape.notesToDrop(t.notes, secondsPerBeat: secondsPerBeat)
        project.perform {
            for note in drop {
                self.project.deleteNote(note, from: t)
            }
        }
    }

    private func rangeKnob() -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Range").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(rangeReadout).font(.caption).foregroundStyle(.secondary)
            }
            Slider(value: $range, in: 0...1) { editing in if !editing { applyRange() } }
                .disabled(track?.notes.isEmpty ?? true)
            HStack { Text("narrow"); Spacer(); Text("wide") }
                .font(.system(size: 9)).foregroundStyle(.tertiary)
        }
    }

    private func knob(_ title: String, low: String, high: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("\(Int(value.wrappedValue * 100))%").font(.caption).foregroundStyle(.secondary)
            }
            Slider(value: value, in: 0...1) { editing in if !editing { regen() } }
            HStack { Text(low); Spacer(); Text(high) }
                .font(.system(size: 9)).foregroundStyle(.tertiary)
        }
    }
}

/// A mini piano-roll strip of the generated topline over the first four bars.
struct MelodyPreview: View {
    let notes: [MIDINote]
    let secPerBar: Double
    let register: Int

    var body: some View {
        Canvas { ctx, size in
            let span = max(secPerBar * 4, 0.001)
            let center = (register + 1) * 12
            let lo = Double(center - 4), hi = Double(center + 15)
            for n in notes where n.start < span {
                let x = CGFloat(n.start / span) * size.width
                let w = max(3, CGFloat(min(n.duration, span) / span) * size.width - 1)
                let norm = (Double(n.pitch) - lo) / (hi - lo)
                let y = (1 - CGFloat(max(0, min(1, norm)))) * (size.height - 8) + 2
                ctx.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: 5), cornerRadius: 2),
                         with: .color(.green.opacity(0.85)))
            }
        }
        .padding(6)
    }
}
