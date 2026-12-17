import SwiftUI

/// The Bass Player: locks an auto-bassline to the chords already in your project.
/// Pick a track to follow and a feel — the bass line regenerates to match.
/// Ghost notes add quiet octave or passing tones on the off-beats.
struct BassPlayerView: View {
    @EnvironmentObject var project: ProjectStore
    @Environment(\.dismiss) private var dismiss
    let trackID: UUID
    /// The amount isn't on BassSettings. Remember it so closing the panel doesn't
    /// drop the choice the next time pattern, octave, or drive rewrites the part.
    @State private var ghostAmount = BassGhostHold.amount

    private let patterns = ["Roots", "Octaves", "Walking", "Arpeggio", "Pump"]

    private var track: Track? { project.tracks.first { $0.id == trackID } }
    private var sources: [Track] { project.chordSources(excluding: trackID) }

    /// Rewrite the part, then add ghosts. Apply still owns pattern, octave, and drive.
    private func regen() {
        BassGhostHold.amount = ghostAmount
        guard let t = track else { return }
        let amount = ghostAmount
        let bar = secPerBar
        project.perform {
            self.project.applyBassPlayer(on: t)
            guard amount != .off, !self.sources.isEmpty, let written = self.track else { return }
            for note in bassGhostNotes(written.notes, amount: amount, secPerBar: bar) {
                self.project.addNote(note, to: written)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Bass Player — \(track?.name ?? "")", systemImage: "guitars.fill").font(.headline)
                Spacer()
                Text("follows your chords").font(.caption).foregroundStyle(.secondary)
            }

            if sources.isEmpty {
                Label("Add an instrument track with chords first — the bass locks to it.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                Picker("Follow", selection: Binding(
                    get: { project.bassFollowID ?? sources.first?.id },
                    set: { project.bassFollowID = $0 })) {
                    ForEach(sources) { Text($0.name).tag(Optional($0.id)) }
                }
                .fixedSize()
                .onChange(of: project.bassFollowID) { _ in regen() }

                Picker("Pattern", selection: $project.bassSettings.pattern) {
                    ForEach(0..<patterns.count, id: \.self) { Text(patterns[$0]).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: project.bassSettings.pattern) { _ in regen() }

                HStack(spacing: 20) {
                    Stepper("Octave: \(project.bassSettings.octave)", value: $project.bassSettings.octave, in: 1...4)
                        .fixedSize()
                        .onChange(of: project.bassSettings.octave) { _ in regen() }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Drive").font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Text("\(Int(project.bassSettings.drive * 100))%").font(.caption).foregroundStyle(.secondary)
                        }
                        Slider(value: $project.bassSettings.drive, in: 0...1) { editing in if !editing { regen() } }
                        HStack { Text("soft"); Spacer(); Text("hard") }
                            .font(.system(size: 9)).foregroundStyle(.tertiary)
                    }
                }

                Picker("Ghost notes", selection: $ghostAmount) {
                    ForEach(BassGhostAmount.allCases) { amount in
                        Text(amount.label).tag(amount)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: ghostAmount) { _ in regen() }

                BassPreview(notes: track?.notes ?? [], secPerBar: secPerBar)
                    .frame(height: 60)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.06)))
            }

            HStack(spacing: 10) {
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
    }

    private var secPerBar: Double { Double(project.beatsPerBar) * 60.0 / max(1, project.tempo) }
}

/// Session memory for the ghost-notes control. Pure note math stays in BassGhosts.
private enum BassGhostHold {
    static var amount: BassGhostAmount = .off
}

/// A low-register strip of the generated bass notes over the first four bars.
struct BassPreview: View {
    let notes: [MIDINote]
    let secPerBar: Double

    var body: some View {
        Canvas { ctx, size in
            let span = max(secPerBar * 4, 0.001)
            let lo = 24.0, hi = 55.0
            for n in notes where n.start < span {
                let x = CGFloat(n.start / span) * size.width
                let w = max(2, CGFloat(min(n.duration, span) / span) * size.width - 1)
                let norm = (Double(n.pitch) - lo) / (hi - lo)
                let y = (1 - CGFloat(max(0, min(1, norm)))) * (size.height - 8) + 2
                ctx.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: 5), cornerRadius: 2),
                         with: .color(.purple.opacity(0.85)))
            }
        }
        .padding(6)
    }
}
