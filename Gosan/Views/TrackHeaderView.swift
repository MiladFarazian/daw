import SwiftUI

struct TrackHeaderView: View {
    @EnvironmentObject var project: ProjectStore
    let track: Track

    @State private var isEditing = false
    @State private var draft = ""
    @State private var heldPeak: Float = 0

    /// Held peak, same scale as the mixer's volume readout: 20 log10, silence as −∞.
    private var peakHoldDB: String {
        let v = heldPeak
        if v <= 0.0001 { return "−∞" }
        return String(format: "%+.0f", 20 * log10(v))
    }

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Palette.color(track.colorIndex).gradient)
                .frame(width: 28, height: 28)
                .overlay(
                    Image(systemName: track.isDrumKit ? "square.grid.3x3.fill" : (track.isInstrument ? "pianokeys" : "waveform"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                )
                .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if isEditing {
                        TextField("Name", text: $draft)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .onSubmit { project.renameTrack(track, to: draft); isEditing = false }
                    } else {
                        Text(track.name)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .onTapGesture(count: 2) { draft = track.name; isEditing = true }
                            .help("Double-click to rename")
                    }
                    Text("\(peakHoldDB) dB")
                        .font(.system(size: 9))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(width: 44, alignment: .trailing)
                        .help("Held peak")
                }
                if track.isDrumKit {
                    Button { project.activeSheet = .stepSequencer(track.id) } label: {
                        Text("Drum Kit").font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help("Open the step sequencer")
                } else if track.isInstrument {
                    Button { project.activeSheet = .pianoRoll(track.id) } label: {
                        Text(PianoRollView.programName(track.program))
                            .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help("Edit notes / change sound")
                }

                HStack(spacing: 6) {
                    Button { project.armTrack(track) } label: {
                        Image(systemName: project.armedTrackID == track.id ? "record.circle.fill" : "record.circle")
                            .foregroundStyle(project.armedTrackID == track.id ? .red : .secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(track.isInstrument
                          ? "Arm for MIDI recording (play your controller, then press Record)"
                          : "Arm so Record lands on this track")

                    Toggle("M", isOn: Binding(
                        get: { track.isMuted },
                        set: { _ in project.toggleMute(track) }
                    ))
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .help("Mute")

                    Toggle("S", isOn: Binding(
                        get: { track.isSoloed },
                        set: { _ in project.toggleSolo(track) }
                    ))
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .tint(.yellow)
                    .help("Solo")

                    Slider(value: Binding(
                        get: { Double(track.volume) },
                        set: { project.setVolume(track, Float($0)) }
                    ), in: 0...1)
                    .controlSize(.mini)
                    .help("Volume")
                }

                HStack(spacing: 6) {
                    Text("L").font(.system(size: 8)).foregroundStyle(.secondary)
                    Slider(value: Binding(
                        get: { Double(track.pan) },
                        set: { project.setPan(track, Float($0)) }
                    ), in: -1...1)
                    .controlSize(.mini)
                    .help("Pan")
                    Text("R").font(.system(size: 8)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)

            TrackMeter(level: project.trackLevels[track.id] ?? 0, heldLevel: $heldPeak)
                .frame(width: 6)
                .padding(.vertical, 10)
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(
            LinearGradient(colors: [Palette.color(track.colorIndex).opacity(0.10), .clear],
                           startPoint: .leading, endPoint: .trailing)
        )
        .contextMenu {
            Button { draft = track.name; isEditing = true } label: { Label("Rename", systemImage: "pencil") }
            Button { project.duplicateTrack(track) } label: { Label("Duplicate Track", systemImage: "plus.square.on.square") }
            Menu {
                Button { project.createGroup(with: [track.id]) } label: { Label("New Group", systemImage: "rectangle.3.group") }
                if !project.groups.isEmpty {
                    Divider()
                    ForEach(project.groups) { g in
                        Button("Add to \(g.name)") { project.addToGroup(track, group: g) }
                    }
                }
                if track.groupID != nil {
                    Divider()
                    Button("Remove from Group") { project.removeFromGroup(track) }
                }
            } label: { Label("Group", systemImage: "rectangle.3.group") }
            Button { project.moveTrack(track, by: -1) } label: { Label("Move Up", systemImage: "arrow.up") }
            Button { project.moveTrack(track, by: 1) } label: { Label("Move Down", systemImage: "arrow.down") }
            Menu {
                ForEach(0..<Palette.colors.count, id: \.self) { i in
                    Button {
                        project.setTrackColor(track, i)
                    } label: {
                        Label("Color \(i + 1)", systemImage: track.colorIndex == i ? "checkmark.circle.fill" : "circle")
                    }
                }
            } label: { Label("Color", systemImage: "paintpalette") }
            Menu {
                Button("Off") { project.setReverb(track, 0) }
                Button("Light") { project.setReverb(track, 0.25) }
                Button("Medium") { project.setReverb(track, 0.5) }
                Button("Heavy") { project.setReverb(track, 0.8) }
            } label: { Label("Reverb", systemImage: "waveform.path.ecg") }
            Menu {
                Button("Off") { project.setDelay(track, 0) }
                Button("Light") { project.setDelay(track, 0.2) }
                Button("Medium") { project.setDelay(track, 0.4) }
                Button("Heavy") { project.setDelay(track, 0.6) }
            } label: { Label("Delay", systemImage: "arrow.triangle.2.circlepath") }
            Menu {
                Button("Off") { project.setCompress(track, 0) }
                Button("Light") { project.setCompress(track, 0.3) }
                Button("Medium") { project.setCompress(track, 0.6) }
                Button("Heavy") { project.setCompress(track, 0.9) }
            } label: { Label("Compressor", systemImage: "rectangle.compress.vertical") }
            Menu {
                Button("Flat") { project.setEQ(track, low: 0, mid: 0, high: 0) }
                Button("Bright") { project.setEQ(track, low: 0, mid: 0, high: 5) }
                Button("Warm") { project.setEQ(track, low: 4, mid: 0, high: -3) }
                Button("Cut Lows") { project.setEQ(track, low: -8, mid: 0, high: 0) }
                Button("Telephone") { project.setEQ(track, low: -10, mid: 4, high: -8) }
            } label: { Label("EQ", systemImage: "slider.vertical.3") }
            Button { project.activeSheet = .automation(track.id) } label: {
                Label("Automation…", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
            }
            if project.tracks.contains(where: { $0.id != track.id }) {
                Menu {
                    ForEach(project.tracks.filter { $0.id != track.id }) { other in
                        Button(other.name) { project.sidechainDuck(target: track, triggerID: other.id) }
                    }
                } label: { Label("Sidechain Duck by…", systemImage: "waveform.path.ecg.rectangle") }
            }
            Button { project.activeSheet = .plugins(track.id) } label: {
                Label("Plugins…", systemImage: "puzzlepiece.extension")
            }
            if track.isDrumKit {
                Divider()
                Button { project.activeSheet = .drummer(track.id) } label: {
                    Label("Drummer…", systemImage: "music.quarternote.3")
                }
                Button { project.activeSheet = .stepSequencer(track.id) } label: {
                    Label("Step Sequencer…", systemImage: "square.grid.3x3.fill")
                }
            } else if track.isInstrument {
                Divider()
                Button { project.activeSheet = .pianoRoll(track.id) } label: {
                    Label("Piano Roll…", systemImage: "pianokeys")
                }
                Menu {
                    Button("Built-in GM Synth") { project.setInstrument(track, nil) }
                    Divider()
                    ForEach(PluginHost.availableInstruments()) { au in
                        Button(au.name) { project.setInstrument(track, PluginHost.ref(for: au)) }
                    }
                    Divider()
                    Button("Open Instrument Editor…") { project.activeSheet = .instrument(track.id) }
                } label: { Label("Instrument", systemImage: "pianokeys.inverse") }
                if !track.notes.isEmpty {
                    Menu {
                        ForEach(ChordColor.allCases) { color in
                            Button(color.label) { project.reharmonizeChords(on: track, color: color) }
                        }
                    } label: { Label("Chord Colors", systemImage: "paintpalette.fill") }
                    Menu {
                        ForEach(ChordSub.allCases) { sub in
                            Button(sub.label) { project.substituteProgression(on: track, sub: sub) }
                        }
                    } label: { Label("Substitute Chords", systemImage: "arrow.triangle.swap") }
                }
            }
            Divider()
            Button { project.bounceTrack(track) } label: {
                Label("Bounce to New Track", systemImage: "square.and.arrow.down.on.square")
            }
            Divider()
            Button(role: .destructive) { project.deleteTrack(track) } label: {
                Label("Delete Track", systemImage: "trash")
            }
        }
    }
}

/// A thin vertical peak meter (green → yellow → red), filling from the bottom.
/// A mark holds the highest level and falls back after about 1.2 seconds of lower input.
struct TrackMeter: View {
    let level: Float   // 0...1 peak
    let heldLevel: Binding<Float>?

    /// Peak time and the latest level, off the view state so a steady meter
    /// doesn't redraw on every clock tick.
    private final class PeakClock {
        var level: Float = 0
        var lastPeak = Date()
    }

    @State private var hold: Float = 0
    @State private var clock = PeakClock()

    private let holdSeconds: TimeInterval = 1.2
    /// Block peaks of a steady tone jitter. Within about 1 dB still counts as holding.
    private let sustainRatio: Float = 0.89

    init(level: Float, heldLevel: Binding<Float>? = nil) {
        self.level = level
        self.heldLevel = heldLevel
    }

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let live = CGFloat(min(1, max(0, level)))
            let held = CGFloat(min(1, max(0, hold)))
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.black.opacity(0.22))
                Capsule()
                    .fill(color)
                    .frame(height: max(0, h * live))
                holdMark
                    .offset(y: -(h - 2) * held)
                    .opacity(hold > 0.0001 ? 1 : 0)
            }
            .clipShape(Capsule())
        }
        .animation(.linear(duration: 0.06), value: level)
        .onAppear { note(level) }
        .onChange(of: level) { _, newLevel in note(newLevel) }
        .task { await watchHold() }
        .help("Track level. The mark holds the peak.")
    }

    /// Black edges around a white tick, so the mark reads on the gray track and on the color fill.
    private var holdMark: some View {
        ZStack {
            Rectangle().fill(Color.black.opacity(0.9))
            Rectangle().fill(Color.white).frame(height: 1)
        }
        .frame(height: 2)
    }

    private func watchHold() async {
        let peakClock = clock
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(50)) }
            catch { return }
            note(peakClock.level)
        }
    }

    private func note(_ raw: Float) {
        let sample = min(1, max(0, raw))
        clock.level = sample
        let now = Date()
        if sample >= hold * sustainRatio {
            clock.lastPeak = now
            guard sample > hold else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                hold = sample
                heldLevel?.wrappedValue = sample
            }
            return
        }
        guard now.timeIntervalSince(clock.lastPeak) >= holdSeconds else { return }
        clock.lastPeak = now
        withAnimation(.easeOut(duration: 0.25)) {
            hold = sample
            heldLevel?.wrappedValue = sample
        }
    }

    private var color: Color {
        if level > 0.9 { return .red }
        if level > 0.7 { return .yellow }
        return .green
    }
}
