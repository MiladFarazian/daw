import SwiftUI
import AppKit

/// One track's lane, with its clips positioned by start time.
struct ClipLaneView: View {
    @EnvironmentObject var project: ProjectStore
    let track: Track
    let pps: Double
    @State private var renameTarget: Clip?
    @State private var renameText = ""

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
                .onTapGesture(count: 2) {
                    if track.isDrumKit { project.activeSheet = .stepSequencer(track.id) }
                    else if track.isInstrument { project.activeSheet = .pianoRoll(track.id) }
                }

            if track.isInstrument {
                InstrumentLanePreview(track: track, pps: pps,
                                      color: Palette.color(track.colorIndex))
                    .allowsHitTesting(false)
            }

            ForEach(track.clips) { clip in
                ClipView(clip: clip, track: track, pps: pps, color: Palette.color(track.colorIndex))
                    .contextMenu {
                        Button { project.splitClipAtPlayhead(clip, on: track) } label: {
                            Label("Split at Playhead", systemImage: "scissors")
                        }
                        .disabled(!project.canSplit(clip))
                        Button { project.duplicateClip(clip, on: track) } label: {
                            Label("Duplicate", systemImage: "plus.square.on.square")
                        }
                        Menu {
                            Button("×2") { project.repeatClip(clip, on: track, times: 1) }
                            Button("×4") { project.repeatClip(clip, on: track, times: 3) }
                            Button("×8") { project.repeatClip(clip, on: track, times: 7) }
                        } label: {
                            Label("Repeat", systemImage: "repeat")
                        }
                        Button {
                            project.setLoop(clip.startTime, clip.startTime + clip.duration)
                            project.seek(to: clip.startTime)
                        } label: {
                            Label("Loop This Section", systemImage: "repeat.circle")
                        }
                        if clip.hasTakes {
                            Menu {
                                ForEach(Array(clip.takes.enumerated()), id: \.element.id) { i, take in
                                    Button { project.selectTake(clip, on: track, index: i) } label: {
                                        Label(take.name,
                                              systemImage: i == clip.activeTake ? "checkmark.circle.fill" : "circle")
                                    }
                                }
                                Divider()
                                Button { project.flattenTakes(clip, on: track) } label: {
                                    Label("Flatten to Active Take", systemImage: "square.stack.3d.down.right")
                                }
                                Menu {
                                    ForEach(Array(clip.takes.enumerated()), id: \.element.id) { i, take in
                                        Button("Use \(take.name) up to playhead") {
                                            project.compUpToPlayhead(clip, on: track, take: i)
                                        }
                                    }
                                } label: { Label("Comp up to Playhead", systemImage: "scissors") }
                                Menu {
                                    ForEach(Array(clip.takes.enumerated()), id: \.element.id) { i, take in
                                        Button(role: .destructive) {
                                            project.deleteTake(clip, on: track, index: i)
                                        } label: { Text("Delete \(take.name)") }
                                    }
                                } label: { Label("Delete Take", systemImage: "trash") }
                            } label: {
                                Label("Takes (\(clip.takes.count))", systemImage: "square.stack.3d.up")
                            }
                        }
                        Button { renameText = clip.name; renameTarget = clip } label: {
                            Label("Rename…", systemImage: "pencil")
                        }
                        Button { project.saveClipAsLoop(clip, on: track) } label: {
                            Label("Save as Loop", systemImage: "square.stack.3d.up")
                        }
                        Button { project.toggleClipMute(clip, on: track) } label: {
                            Label(clip.muted ? "Unmute Clip" : "Mute Clip",
                                  systemImage: clip.muted ? "speaker" : "speaker.slash")
                        }
                        Button { project.copyClip(clip) } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                        Button { project.cutClip(clip, on: track) } label: {
                            Label("Cut", systemImage: "scissors.badge.ellipsis")
                        }
                        Button { project.pasteClip(onto: track) } label: {
                            Label("Paste at Playhead", systemImage: "doc.on.clipboard")
                        }
                        .disabled(project.clipboard == nil)
                        Menu {
                            ForEach([6.0, 3.0, 0.0, -3.0, -6.0, -12.0], id: \.self) { db in
                                Button(db == 0 ? "0 dB (reset)" : String(format: "%+.0f dB", db)) {
                                    project.setClipGain(clip, on: track, db: db)
                                }
                            }
                        } label: {
                            Label("Gain", systemImage: "speaker.wave.2")
                        }
                        Button { project.normalizeClip(clip, on: track) } label: {
                            Label("Normalize", systemImage: "arrow.up.to.line")
                        }
                        Menu {
                            Button("Linear") { project.setFadeCurve(clip, on: track, equalPower: false) }
                            Button("Equal-power") { project.setFadeCurve(clip, on: track, equalPower: true) }
                        } label: {
                            Label("Fade Curve", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                        }
                        Button { project.crossfadeWithNext(clip, on: track) } label: {
                            Label("Crossfade with Next", systemImage: "arrow.left.arrow.right")
                        }
                        Button { project.trimSilence(clip, on: track) } label: {
                            Label("Trim Silence", systemImage: "scissors")
                        }
                        Button { project.quantizeClip(clip, on: track) } label: {
                            Label("Quantize to Grid", systemImage: "grid")
                        }
                        Button { project.reverseClip(clip, on: track) } label: {
                            Label("Reverse", systemImage: "arrow.uturn.backward")
                        }
                        Button {
                            project.fitClipToProject(clip, on: track, matchKey: true)
                        } label: {
                            Label(project.scaleLockEnabled ? "Fit to Project (tempo + key)"
                                                           : "Fit to Project Tempo",
                                  systemImage: "wand.and.rays")
                        }
                        Menu {
                            Button("0.5× (slower, 2× longer)") { project.timeStretchClip(clip, on: track, rate: 0.5) }
                            Button("0.75× speed") { project.timeStretchClip(clip, on: track, rate: 0.75) }
                            Button("1.5× speed") { project.timeStretchClip(clip, on: track, rate: 1.5) }
                            Button("2× (faster, ½ length)") { project.timeStretchClip(clip, on: track, rate: 2.0) }
                        } label: {
                            Label("Time-stretch", systemImage: "timeline.selection")
                        }
                        Menu {
                            Button("Down octave (−12)") { project.pitchShiftClip(clip, on: track, semitones: -12) }
                            Button("Down 5th (−7)") { project.pitchShiftClip(clip, on: track, semitones: -7) }
                            Button("Down 2 (−2)") { project.pitchShiftClip(clip, on: track, semitones: -2) }
                            Button("Up 2 (+2)") { project.pitchShiftClip(clip, on: track, semitones: 2) }
                            Button("Up 5th (+7)") { project.pitchShiftClip(clip, on: track, semitones: 7) }
                            Button("Up octave (+12)") { project.pitchShiftClip(clip, on: track, semitones: 12) }
                        } label: {
                            Label("Pitch Shift", systemImage: "tuningfork")
                        }
                        Menu {
                            Button("Gentle") { project.tuneClip(clip, on: track, strength: 0.5) }
                            Button("Medium") { project.tuneClip(clip, on: track, strength: 0.8) }
                            Button("Hard (snap)") { project.tuneClip(clip, on: track, strength: 1.0) }
                        } label: {
                            Label(project.scaleLockEnabled ? "Tune to Key" : "Tune (nearest note)",
                                  systemImage: "music.mic")
                        }
                        Divider()
                        Button { project.vocalRescue(clip) } label: {
                            Label("Vocal Rescue (enhance → master)", systemImage: "wand.and.stars")
                        }
                        Divider()
                        Button { project.splitStems(of: clip) } label: {
                            Label("Split into Stems", systemImage: "square.stack")
                        }
                        Button { project.analyze(clip) } label: {
                            Label("Analyze (key · BPM · chords)", systemImage: "magnifyingglass")
                        }
                        Button { project.enhanceVocal(clip) } label: {
                            Label("Enhance (de-reverb · denoise)", systemImage: "sparkles")
                        }
                        Button { project.master(clip) } label: {
                            Label("Master", systemImage: "dial.high")
                        }
                        Button { project.sendClipToMoises(clip) } label: {
                            Label("Send to Moises (manual)…", systemImage: "arrow.up.forward.app")
                        }
                        if clip.asset.sunoClipID != nil {
                            Divider()
                            Menu {
                                Button { project.splitStemsSuno(of: clip) } label: {
                                    Label("Split to Stems (Suno)", systemImage: "square.stack")
                                }
                                Button { project.activeSheet = .extendClip(clip.id) } label: {
                                    Label("Extend with Suno…", systemImage: "arrow.right.to.line")
                                }
                                Button { project.activeSheet = .regenerateSection(clip.id) } label: {
                                    Label("Regenerate from here…", systemImage: "arrow.triangle.2.circlepath")
                                }
                            } label: {
                                Label("Suno", systemImage: "sparkles")
                            }
                        }
                        Divider()
                        Button(role: .destructive) { project.deleteClip(clip, on: track) } label: {
                            Label("Delete Clip", systemImage: "trash")
                        }
                        Button(role: .destructive) { rippleDelete(clip) } label: {
                            Label("Ripple Delete", systemImage: "arrow.left.to.line")
                        }
                        Button(role: .destructive) { project.deleteTrack(track) } label: {
                            Label("Delete Track", systemImage: "trash.slash")
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dropDestination(for: URL.self) { urls, location in
            project.importAudio(urls: urls, onto: track, at: Double(location.x) / pps)
            return true
        }
        .alert("Rename Clip", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let clip = renameTarget { project.renameClip(clip, on: track, to: renameText) }
                renameTarget = nil
            }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        }
    }

    /// Delete `clip`, then pull every later clip on this track back by the
    /// removed length so the gap closes. `deleteClip` drops the track when
    /// its last clip goes; in that case there is nothing left to move.
    /// The delete and the shifts are one undo step. Each shift still snaps.
    private func rippleDelete(_ clip: Clip) {
        let shifts = rippleShifts(clipStarts: track.clips.map(\.startTime),
                                  removedStart: clip.startTime,
                                  removedDuration: clip.duration)
        let lane = track
        project.perform {
            self.project.deleteClip(clip, on: lane)
            guard self.project.tracks.contains(where: { $0.id == lane.id }) else { return }
            for shift in shifts {
                guard lane.clips.indices.contains(shift.index) else { continue }
                let later = lane.clips[shift.index]
                guard later.id != clip.id else { continue }
                // moveClip takes a pixel delta and snaps. shift.delta is -duration.
                let dx = CGFloat(shift.delta * self.project.pixelsPerSecond)
                self.project.moveClip(later, on: lane, byPixels: dx)
            }
        }
    }
}

/// A read-only mini piano-roll preview of an instrument track's notes in its lane.
struct InstrumentLanePreview: View {
    let track: Track
    let pps: Double
    let color: Color

    private let lowPitch = 36, highPitch = 84

    var body: some View {
        GeometryReader { geo in
            let span = CGFloat(highPitch - lowPitch)
            ZStack(alignment: .topLeading) {
                ForEach(Array(midiPhrases(track.notes).enumerated()), id: \.offset) { _, phrase in
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(color.opacity(0.45), lineWidth: 1)
                        .frame(width: max(4, CGFloat(phrase.end - phrase.start) * pps), height: geo.size.height - 2)
                        .offset(x: CGFloat(phrase.start) * pps, y: 1)
                }
                ForEach(track.notes) { note in
                    let clamped = max(lowPitch, min(highPitch, note.pitch))
                    let y = (1 - CGFloat(clamped - lowPitch) / span) * (geo.size.height - 4)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(color)
                        .frame(width: max(3, CGFloat(note.duration) * pps), height: 3)
                        .offset(x: CGFloat(note.start) * pps, y: y + 2)
                }
                if track.notes.isEmpty {
                    Text("Instrument — double-click to add notes")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .padding(6)
                }
            }
        }
    }
}

/// A clip block: drag the body to move it, drag either edge to trim.
struct ClipView: View {
    @EnvironmentObject var project: ProjectStore
    let clip: Clip
    let track: Track
    let pps: Double
    let color: Color

    @State private var dragX: CGFloat = 0
    @State private var trimLeadingX: CGFloat = 0
    @State private var trimTrailingX: CGFloat = 0
    @State private var fadeInDelta: CGFloat = 0
    @State private var fadeOutDelta: CGFloat = 0

    private let handleWidth: CGFloat = 9

    private var isSelected: Bool { project.selectedClipID == clip.id }
    private var baseWidth: CGFloat { max(2, CGFloat(clip.duration) * pps) }
    private var visualX: CGFloat { CGFloat(clip.startTime) * pps + dragX + trimLeadingX }
    private var visualWidth: CGFloat { max(handleWidth * 2, baseWidth - trimLeadingX + trimTrailingX) }
    private var fadeInWidth: CGFloat { max(0, CGFloat(clip.fadeIn) * pps + fadeInDelta) }
    private var fadeOutWidth: CGFloat { max(0, CGFloat(clip.fadeOut) * pps - fadeOutDelta) }

    private var startFraction: Double {
        clip.asset.duration > 0 ? clip.offset / clip.asset.duration : 0
    }
    private var endFraction: Double {
        clip.asset.duration > 0 ? (clip.offset + clip.duration) / clip.asset.duration : 1
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6).fill(color.opacity(isSelected ? 0.30 : 0.18))

            WaveformView(peaks: clip.asset.peaks, color: color,
                         startFraction: startFraction, endFraction: endFraction)
                .padding(.horizontal, 4)
                .padding(.top, 18)
                .padding(.bottom, 6)

            // GarageBand-style colored header bar with the clip name in white.
            ZStack(alignment: .leading) {
                UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6)
                    .fill(color.opacity(isSelected ? 1 : 0.85))
                    .frame(height: 15)
                HStack(spacing: 3) {
                    if clip.hasTakes {
                        Image(systemName: "square.stack.3d.up.fill").font(.system(size: 8))
                        Text("\(clip.activeTake + 1)/\(clip.takes.count)").font(.system(size: 8, weight: .bold))
                    }
                    Text(clip.name)
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
            }

            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(color.opacity(isSelected ? 1 : 0.6), lineWidth: isSelected ? 2 : 1)

            // Fade triangles
            Canvas { ctx, size in
                if fadeInWidth > 0.5 {
                    var p = Path()
                    p.move(to: CGPoint(x: 0, y: 0))
                    p.addLine(to: CGPoint(x: min(fadeInWidth, size.width), y: 0))
                    p.addLine(to: CGPoint(x: 0, y: size.height))
                    p.closeSubpath()
                    ctx.fill(p, with: .color(.black.opacity(0.3)))
                }
                if fadeOutWidth > 0.5 {
                    var p = Path()
                    p.move(to: CGPoint(x: size.width, y: 0))
                    p.addLine(to: CGPoint(x: max(0, size.width - fadeOutWidth), y: 0))
                    p.addLine(to: CGPoint(x: size.width, y: size.height))
                    p.closeSubpath()
                    ctx.fill(p, with: .color(.black.opacity(0.3)))
                }
            }
            .allowsHitTesting(false)

            if isSelected {
                fadeHandle(x: fadeInWidth, gesture: fadeInDrag)
                fadeHandle(x: visualWidth - fadeOutWidth, gesture: fadeOutDrag)
            }
        }
        .opacity(clip.muted ? 0.4 : 1)
        .frame(width: visualWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(moveGesture)
        .overlay(alignment: .leading) { handle(gesture: leadingTrim) }
        .overlay(alignment: .trailing) { handle(gesture: trailingTrim) }
        .padding(.vertical, 6)
        .offset(x: visualX)
    }

    private func fadeHandle<G: Gesture>(x: CGFloat, gesture: G) -> some View {
        Circle()
            .fill(.white)
            .overlay(Circle().stroke(color, lineWidth: 1))
            .frame(width: 9, height: 9)
            .offset(x: x - 4.5, y: 2)
            .gesture(gesture)
    }

    private var fadeInDrag: some Gesture {
        DragGesture()
            .onChanged { fadeInDelta = $0.translation.width }
            .onEnded { _ in project.setFadeIn(clip, on: track, byPixels: fadeInDelta); fadeInDelta = 0 }
    }

    private var fadeOutDrag: some Gesture {
        DragGesture()
            .onChanged { fadeOutDelta = $0.translation.width }
            .onEnded { _ in project.setFadeOut(clip, on: track, byPixels: fadeOutDelta); fadeOutDelta = 0 }
    }

    private var moveGesture: some Gesture {
        DragGesture()
            .onChanged { dragX = $0.translation.width }
            .onEnded { value in
                if abs(value.translation.width) < 3 {
                    project.selectClip(clip.id)   // a click, not a drag
                } else {
                    project.moveClip(clip, on: track, byPixels: dragX)
                }
                dragX = 0
            }
    }

    private func handle<G: Gesture>(gesture: G) -> some View {
        Rectangle()
            .fill(color.opacity(0.001)) // invisible but hit-testable
            .frame(width: handleWidth)
            .overlay(
                Capsule().fill(color.opacity(0.8)).frame(width: 2, height: 14)
            )
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .highPriorityGesture(gesture)
    }

    private var leadingTrim: some Gesture {
        DragGesture()
            .onChanged { value in
                let maxIn = CGFloat(clip.duration - 0.1) * CGFloat(pps)
                let maxOut = CGFloat(clip.offset) * CGFloat(pps)
                trimLeadingX = min(max(value.translation.width, -maxOut), maxIn)
            }
            .onEnded { _ in
                project.trimClipStart(clip, on: track, byPixels: trimLeadingX)
                trimLeadingX = 0
            }
    }

    private var trailingTrim: some Gesture {
        DragGesture()
            .onChanged { value in
                let maxExtend = CGFloat(clip.asset.duration - clip.offset - clip.duration) * CGFloat(pps)
                let maxShrink = CGFloat(clip.duration - 0.1) * CGFloat(pps)
                trimTrailingX = min(max(value.translation.width, -maxShrink), maxExtend)
            }
            .onEnded { _ in
                project.trimClipEnd(clip, on: track, byPixels: trimTrailingX)
                trimTrailingX = 0
            }
    }
}

/// Draws a symmetric waveform from a normalized peak envelope (optionally a sub-range).
struct WaveformView: View {
    let peaks: [Float]
    let color: Color
    var startFraction: Double = 0
    var endFraction: Double = 1

    var body: some View {
        Canvas { context, size in
            guard peaks.count > 1 else { return }
            let start = max(0, min(peaks.count - 1, Int(Double(peaks.count) * startFraction)))
            let end = max(start + 1, min(peaks.count, Int(Double(peaks.count) * endFraction)))
            let slice = peaks[start..<end]
            guard !slice.isEmpty else { return }

            let midY = size.height / 2
            let step = size.width / CGFloat(slice.count)
            var path = Path()
            for (index, peak) in slice.enumerated() {
                let x = CGFloat(index) * step
                let amplitude = CGFloat(peak) * midY
                path.move(to: CGPoint(x: x, y: midY - amplitude))
                path.addLine(to: CGPoint(x: x, y: midY + amplitude))
            }
            context.stroke(path, with: .color(color.opacity(0.85)), lineWidth: max(0.6, step * 0.7))
        }
    }
}
