import SwiftUI
import AppKit

/// Musical position in the transport LCD.
///
/// Shows bar.beat.tick — bar and beat are 1-based, and each beat is split into
/// 960 ticks for display only. Click the readout and type a bar.beat, such as
/// 5.3, to move the playhead. Input that isn't a bar and beat in the current
/// meter does nothing.
struct BarsBeatsField: View {
    @EnvironmentObject var project: ProjectStore

    @State private var isEditing = false
    @State private var draft = ""
    /// Readout captured when editing began. Committing this text does nothing,
    /// even if the playhead has since moved.
    @State private var openedAt = ""
    /// False until the field has actually taken focus, so a blip while it appears
    /// doesn't immediately commit and close it.
    @State private var armed = false
    @FocusState private var focused: Bool

    /// Same green as the seconds readout in the transport LCD.
    private let lcd = Color(red: 0.65, green: 0.95, blue: 0.85)

    private var readout: String {
        BarsBeats.format(
            time: project.currentTime,
            tempo: project.tempo,
            points: project.tempoPoints,
            beatsPerBar: project.beatsPerBar
        )
    }

    var body: some View {
        Group {
            if isEditing {
                TextField("5.3", text: $draft)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .focused($focused)
                    .onAppear {
                        // Already focused: arm now. Otherwise asking for focus arms via onChange.
                        if focused {
                            armed = true
                            selectAll()
                        } else {
                            focused = true
                        }
                    }
                    .onSubmit { commit() }
                    .onExitCommand {
                        // Treat Escape as unchanged text so a focus-loss commit does not seek.
                        openedAt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        isEditing = false
                    }
                    .onChange(of: focused) { _, isFocused in
                        if isFocused {
                            armed = true
                            selectAll()
                        } else if armed {
                            commit()
                        }
                    }
            } else {
                Text(readout)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        draft = readout
                        openedAt = readout
                        armed = false
                        isEditing = true
                    }
                    .help("Type a bar.beat to locate — for example 5.3")
            }
        }
        .font(.system(size: 14, weight: .medium, design: .monospaced))
        .foregroundStyle(lcd)
        .tint(lcd)
        .lineLimit(1)
        .frame(width: 96, alignment: .center)
    }

    /// Seek when `draft` names a real position. The same tick, and anything
    /// unparsable, leaves the playhead alone so dismissing the field doesn't
    /// restart playback.
    private func commit() {
        guard isEditing else { return }
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        isEditing = false
        guard typed != openedAt else { return }
        guard let seconds = BarsBeats.seconds(
            from: typed,
            tempo: project.tempo,
            points: project.tempoPoints,
            beatsPerBar: project.beatsPerBar
        ) else { return }
        let landed = BarsBeats.format(
            time: seconds,
            tempo: project.tempo,
            points: project.tempoPoints,
            beatsPerBar: project.beatsPerBar
        )
        guard landed != readout else { return }
        project.seek(to: seconds)
    }

    private func selectAll() {
        DispatchQueue.main.async {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        }
    }
}

/// Bar.beat.tick conversion for the transport locator. Ticks are a display grid;
/// seeking still goes through seconds.
private enum BarsBeats {
    static let ticksPerBeat = 960

    static func format(time: TimeInterval, tempo: Double, points: [TempoPoint], beatsPerBar: Int) -> String {
        format(beats: secondsToBeats(time, base: tempo, points: points), beatsPerBar: beatsPerBar)
    }

    static func seconds(from text: String, tempo: Double, points: [TempoPoint], beatsPerBar: Int) -> TimeInterval? {
        guard let beat = beats(parsing: text, beatsPerBar: beatsPerBar) else { return nil }
        // beatsToSeconds only honors tempo changes that already carry a beat.
        // Stamp any saved with beat < 0 from the same time map the readout uses.
        let map = stamped(points, tempo: tempo)
        let seconds = beatsToSeconds(beat, base: tempo, points: map)
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }

    private static func format(beats: Double, beatsPerBar: Int) -> String {
        let perBar = max(1, beatsPerBar)
        guard beats.isFinite else { return "1.1.000" }
        let scaled = (max(0, beats) * Double(ticksPerBeat)).rounded()
        guard scaled.isFinite, scaled >= 0, scaled < Double(Int.max) else { return "1.1.000" }
        let total = Int(scaled)
        let ticksPerBar = perBar * ticksPerBeat
        let bar = total / ticksPerBar + 1
        let intoBar = total % ticksPerBar
        let beat = intoBar / ticksPerBeat + 1
        let tick = intoBar % ticksPerBeat
        return String(format: "%d.%d.%03d", bar, beat, tick)
    }

    /// `bar.beat` or `bar.beat.tick`. Bar and beat are 1-based; tick is 0..<960.
    /// Beat has to fall inside the current meter.
    private static func beats(parsing text: String, beatsPerBar: Int) -> Double? {
        let perBar = max(1, beatsPerBar)
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let bar = whole(parts[0]), let beat = whole(parts[1]) else { return nil }
        guard bar >= 1, bar <= 1_000_000, beat >= 1, beat <= perBar else { return nil }
        var tick = 0
        if parts.count == 3 {
            guard let parsed = whole(parts[2]), (0..<ticksPerBeat).contains(parsed) else { return nil }
            tick = parsed
        }
        let wholeBeats = (bar - 1) * perBar + (beat - 1)
        return Double(wholeBeats) + Double(tick) / Double(ticksPerBeat)
    }

    private static func whole(_ part: String) -> Int? {
        guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(part)
    }

    private static func stamped(_ points: [TempoPoint], tempo: Double) -> [TempoPoint] {
        guard points.contains(where: { $0.beat < 0 }) else { return points }
        return points.map { point in
            guard point.beat < 0 else { return point }
            var copy = point
            copy.beat = secondsToBeats(point.time, base: tempo, points: points)
            return copy
        }
    }
}
