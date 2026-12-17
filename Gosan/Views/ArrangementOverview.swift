import SwiftUI
import AppKit

/// A short, full-song minimap: one row of colored blocks per track, marker
/// ticks, the loop region, and the playhead. Clicking seeks. The timeline
/// keeps its own scroll view; this strip does not try to move it.
struct ArrangementOverview: View {
    @EnvironmentObject var project: ProjectStore

    /// Matches `TimelineView`'s pinned header column so the map starts where the lanes do.
    private let headerWidth: CGFloat = 188
    private let overviewHeight: CGFloat = 44
    /// An empty or tiny song still spans a few bars, so the scale is never zero.
    private let minimumBars = 4

    var body: some View {
        let length = songLength
        HStack(spacing: 0) {
            Text("Overview")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(width: headerWidth, height: overviewHeight, alignment: .leading)
                .background(.bar)

            Divider()

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                Canvas { context, size in
                    draw(in: &context, size: size, length: length)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture().onEnded { value in
                        let fraction = min(1, max(0, value.location.x / width))
                        project.seek(to: Double(fraction) * length)
                    }
                )
            }
            .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
            .help("Click to move the playhead")
        }
        .frame(height: overviewHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Arrangement overview")
        .accessibilityValue(Text(timecode(project.currentTime)))
        .accessibilityHint("Click to move the playhead")
    }

    /// Furthest clip or note (`Track.endTime`), or a MIDI region that sits past
    /// that, and at least four bars.
    private var songLength: TimeInterval {
        var contentEnd = project.tracks.map(\.endTime).max() ?? 0
        for track in project.tracks where !track.regions.isEmpty {
            for region in track.regions {
                let end = beatsToSeconds(max(0, region.startBeat) + max(0, region.lengthBeats),
                                         base: project.tempo, points: project.tempoPoints)
                contentEnd = max(contentEnd, end)
            }
        }
        let secondsPerBar = Double(max(1, project.beatsPerBar)) * 60.0 / max(30, project.tempo)
        return max(contentEnd, secondsPerBar * Double(minimumBars))
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, length: TimeInterval) {
        guard size.width > 0, size.height > 0, length > 0 else { return }
        drawBars(in: &context, size: size, length: length)
        drawLoop(in: &context, size: size, length: length, onTop: false)

        let tracks = project.tracks
        if !tracks.isEmpty {
            let rowH = size.height / CGFloat(tracks.count)
            for (index, track) in tracks.enumerated() {
                let y = CGFloat(index) * rowH
                let height = index == tracks.count - 1 ? size.height - y : rowH
                let row = CGRect(x: 0, y: y, width: size.width, height: height)
                let color = Palette.color(track.colorIndex)
                context.fill(Path(row), with: .color(color.opacity(0.07)))
                if index > 0, height >= 4 {
                    var separator = Path()
                    separator.move(to: CGPoint(x: 0, y: row.minY))
                    separator.addLine(to: CGPoint(x: size.width, y: row.minY))
                    context.stroke(separator, with: .color(Color.primary.opacity(0.08)), lineWidth: 0.5)
                }
                let inset: CGFloat = height >= 5 ? 1 : 0
                let blockH = max(1, height - inset * 2)
                for span in midiSpans(for: track) {
                    fillBlock(span.start, duration: span.end - span.start, length: length,
                              y: y + inset, height: blockH, width: size.width,
                              color: color.opacity(0.85), in: &context)
                }
                for clip in track.clips where clip.duration > 0 {
                    fillBlock(clip.startTime, duration: clip.duration, length: length,
                              y: y + inset, height: blockH, width: size.width,
                              color: color.opacity(clip.muted ? 0.35 : 0.92), in: &context)
                }
            }
        }

        drawLoop(in: &context, size: size, length: length, onTop: true)

        for marker in project.markers {
            let x = xPosition(marker.time, length: length, width: size.width)
            strokeVertical(x, in: &context, size: size, color: Color.black.opacity(0.45), width: 2.5)
            strokeVertical(x, in: &context, size: size, color: Color.purple.opacity(0.95), width: 1)
            let flag = CGRect(x: x, y: 1, width: 5, height: 4)
            context.fill(Path(roundedRect: flag, cornerRadius: 1), with: .color(Color.purple.opacity(0.95)))
        }

        let playTime = min(max(0, project.currentTime), length)
        let playX = min(max(xPosition(playTime, length: length, width: size.width), 0.75),
                        max(0.75, size.width - 0.75))
        strokeVertical(playX, in: &context, size: size, color: Color.black.opacity(0.55), width: 3)
        strokeVertical(playX, in: &context, size: size, color: .red, width: 1.5)
    }

    private func drawBars(in context: inout GraphicsContext, size: CGSize, length: TimeInterval) {
        let bpb = max(1, project.beatsPerBar)
        let times = beatTimes(base: project.tempo, points: project.tempoPoints, until: length)
        guard times.count > bpb else { return }
        let barPx = CGFloat((times[bpb] - times[0]) / length) * size.width
        guard barPx >= 3 else { return }
        var lastX: CGFloat = -100
        for index in Swift.stride(from: 0, to: times.count, by: bpb) {
            let x = xPosition(times[index], length: length, width: size.width)
            guard x - lastX >= 3 else { continue }
            lastX = x
            strokeVertical(x, in: &context, size: size, color: Color.primary.opacity(0.16), width: 0.75)
        }
    }

    /// Translucent band behind the blocks, then a thin cap so the region stays
    /// visible once clips are drawn on top of it.
    private func drawLoop(in context: inout GraphicsContext, size: CGSize, length: TimeInterval, onTop: Bool) {
        guard project.loopEnabled, project.loopEnd > project.loopStart else { return }
        let start = max(0, project.loopStart)
        let end = min(project.loopEnd, length)
        guard end > start else { return }
        let x = xPosition(start, length: length, width: size.width)
        let w = max(1, xPosition(end, length: length, width: size.width) - x)
        if onTop {
            context.fill(Path(CGRect(x: x, y: 0, width: w, height: 3)),
                         with: .color(Color.yellow.opacity(0.9)))
        } else {
            context.fill(Path(CGRect(x: x, y: 0, width: w, height: size.height)),
                         with: .color(Color.yellow.opacity(0.14)))
        }
    }

    /// Instrument phrases, drawn in the track color like clips. Regions win when
    /// the track is arranged that way; otherwise notes collapse into phrases.
    private func midiSpans(for track: Track) -> [(start: TimeInterval, end: TimeInterval)] {
        if !track.regions.isEmpty {
            return track.regions.compactMap { region in
                let startBeat = max(0, region.startBeat)
                let start = beatsToSeconds(startBeat, base: project.tempo, points: project.tempoPoints)
                let end = beatsToSeconds(startBeat + max(0, region.lengthBeats),
                                         base: project.tempo, points: project.tempoPoints)
                guard end - start > 0.001 else { return nil }
                return (start, end)
            }
        }
        return midiPhrases(track.notes).compactMap { phrase in
            guard phrase.end - phrase.start > 0.001 else { return nil }
            return (phrase.start, phrase.end)
        }
    }

    private func fillBlock(_ start: TimeInterval, duration: TimeInterval, length: TimeInterval,
                           y: CGFloat, height: CGFloat, width: CGFloat, color: Color,
                           in context: inout GraphicsContext) {
        guard duration > 0, start < length, start + duration > 0 else { return }
        let x = xPosition(start, length: length, width: width)
        let endX = xPosition(min(length, start + duration), length: length, width: width)
        let blockW = max(1.5, endX - x)
        let rect = CGRect(x: x, y: y, width: blockW, height: height)
        let radius = min(1.5, rect.height / 2, rect.width / 2)
        context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
    }

    private func xPosition(_ time: TimeInterval, length: TimeInterval, width: CGFloat) -> CGFloat {
        CGFloat(min(max(0, time), length) / length) * width
    }

    private func strokeVertical(_ x: CGFloat, in context: inout GraphicsContext, size: CGSize,
                                color: Color, width: CGFloat) {
        var line = Path()
        line.move(to: CGPoint(x: x, y: 0))
        line.addLine(to: CGPoint(x: x, y: size.height))
        context.stroke(line, with: .color(color), lineWidth: width)
    }
}
