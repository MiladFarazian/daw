import SwiftUI

/// Draw volume, pan, send, and EQ automation for a track. Click empty space to add a
/// breakpoint, drag a point to move it, right-click to delete it. Playback is linear
/// between breakpoints and flat outside; Ease and S-curve bake extra breakpoints so
/// that line follows the bend. Linear leaves the lane unchanged.
struct AutomationView: View {
    @EnvironmentObject var project: ProjectStore
    @Environment(\.dismiss) private var dismiss
    let trackID: UUID

    private let pps: CGFloat = 80
    private var track: Track? { project.tracks.first { $0.id == trackID } }
    private var duration: TimeInterval { max(8, (track?.endTime ?? 4) + 2) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Automation — \(track?.name ?? "")", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
            Divider()

            HStack {
                Image(systemName: "hand.tap")
                Text("Click empty space to add a point · drag a point to move · right-click to delete")
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.vertical, 6)
            Divider()

            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 12) {
                    if let track {
                        AutomationLane(title: "Volume", lane: \.volumeAutomation, range: 0...1,
                                       defaultValue: track.volume, points: track.volumeAutomation,
                                       track: track, duration: duration, pps: pps)
                        AutomationLane(title: "Pan (L … R)", lane: \.panAutomation, range: -1...1,
                                       defaultValue: track.pan, points: track.panAutomation,
                                       track: track, duration: duration, pps: pps)
                        AutomationLane(title: "Reverb", lane: \.reverbAutomation, range: 0...1,
                                       defaultValue: track.reverb, points: track.reverbAutomation,
                                       track: track, duration: duration, pps: pps)
                        AutomationLane(title: "Delay", lane: \.delayAutomation, range: 0...1,
                                       defaultValue: track.delay, points: track.delayAutomation,
                                       track: track, duration: duration, pps: pps)
                        AutomationLane(title: "EQ Low (dB)", lane: \.eqLowAutomation, range: -12...12,
                                       defaultValue: track.eqLow, points: track.eqLowAutomation,
                                       track: track, duration: duration, pps: pps)
                        AutomationLane(title: "EQ Mid (dB)", lane: \.eqMidAutomation, range: -12...12,
                                       defaultValue: track.eqMid, points: track.eqMidAutomation,
                                       track: track, duration: duration, pps: pps)
                        AutomationLane(title: "EQ High (dB)", lane: \.eqHighAutomation, range: -12...12,
                                       defaultValue: track.eqHigh, points: track.eqHighAutomation,
                                       track: track, duration: duration, pps: pps)
                    }
                }
                .padding(12)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
    }
}

/// One envelope. Ease and S-curve insert interior breakpoints; the dots stay draggable.
private struct AutomationLane: View {
    @EnvironmentObject var project: ProjectStore
    let title: String
    let lane: WritableKeyPath<Track, [AutomationPoint]>
    let range: ClosedRange<Float>
    let defaultValue: Float
    let points: [AutomationPoint]
    let track: Track
    let duration: TimeInterval
    let pps: CGFloat

    @State private var curve: AutomationCurve = .linear
    /// Corners the current curve was built from. Empty means the points on
    /// screen are the corners. Switching curves rebuilds from these, so a
    /// second shape does not stack on the samples of the first.
    @State private var anchors: [AutomationPoint] = []
    @State private var ignoreCurveChange = false

    var body: some View {
        let width = CGFloat(duration) * pps
        let height: CGFloat = 84
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title).font(.subheadline.weight(.medium))
                Picker("Curve", selection: $curve) {
                    ForEach(AutomationCurve.allCases) { shape in
                        Text(shape.rawValue).tag(shape)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(maxWidth: 340)
                .disabled(points.count < 2 && anchors.count < 2)
                .help("Ease and S-curve bend each segment. Picking another shape rebuilds from the same corners. Linear puts those corners back. Editing a point keeps your edit and clears the shape.")
                .onChange(of: curve) { _, newCurve in
                    if ignoreCurveChange {
                        ignoreCurveChange = false
                        return
                    }
                    bake(newCurve)
                }
                Spacer()
                Button("Clear") { project.clearAutomation(track, lane) }
                    .controlSize(.small).disabled(points.isEmpty)
            }
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.05))
                // baseline (current static value)
                let baseY = yFor(defaultValue, range: range, height: height)
                Path { p in p.move(to: CGPoint(x: 0, y: baseY)); p.addLine(to: CGPoint(x: width, y: baseY)) }
                    .stroke(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                // envelope line
                if points.count >= 2 {
                    Path { p in
                        for (i, pt) in points.enumerated() {
                            let point = CGPoint(x: CGFloat(pt.time) * pps, y: yFor(pt.value, range: range, height: height))
                            i == 0 ? p.move(to: point) : p.addLine(to: point)
                        }
                    }
                    .stroke(Color.accentColor, lineWidth: 1.5)
                }

                // breakpoints (drag to move; right-click to delete)
                ForEach(points) { pt in
                    AutomationDot(point: pt, lane: lane, track: track, range: range, height: height, pps: pps,
                                  onEdit: { userEdited() })
                }
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { value in
                let time = max(0, Double(value.location.x / pps))
                let v = valueFor(value.location.y, range: range, height: height)
                userEdited()
                project.addAutomationPoint(track, lane, time: time, value: v)
            })
        }
        .onChange(of: points.count) { _, count in
            if count < 2, curve != .linear { curve = .linear }
        }
    }

    /// A drag, delete, or new point keeps that edit and drops the remembered corners,
    /// so Linear does not throw the edit away.
    private func userEdited() {
        anchors = []
        guard curve != .linear else { return }
        ignoreCurveChange = true
        curve = .linear
    }

    /// Rebuild the lane from its corners. Linear writes the corners back.
    /// Ease and S-curve replace the lane, so a second shape does not stack.
    private func bake(_ newCurve: AutomationCurve) {
        let source = anchors.isEmpty ? points : anchors
        guard source.count >= 2 else {
            if newCurve != .linear, curve != .linear { curve = .linear }
            return
        }
        if newCurve == .linear {
            project.replaceAutomation(track, lane, with: source)
            anchors = []
            return
        }
        if anchors.isEmpty { anchors = source }
        let samples = automationCurvePoints(source, curve: newCurve)
        var next = source
        for sample in samples {
            next.append(AutomationPoint(time: sample.time, value: sample.value))
        }
        project.perform {
            self.project.replaceAutomation(track, lane, with: next)
        }
    }

    private func yFor(_ value: Float, range: ClosedRange<Float>, height: CGFloat) -> CGFloat {
        let t = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        return height - CGFloat(t) * height
    }
    private func valueFor(_ y: CGFloat, range: ClosedRange<Float>, height: CGFloat) -> Float {
        let t = Float(1 - max(0, min(height, y)) / height)
        return range.lowerBound + t * (range.upperBound - range.lowerBound)
    }
}

/// A draggable automation breakpoint (commits to the model on drag end).
private struct AutomationDot: View {
    @EnvironmentObject var project: ProjectStore
    let point: AutomationPoint
    let lane: WritableKeyPath<Track, [AutomationPoint]>
    let track: Track
    let range: ClosedRange<Float>
    let height: CGFloat
    let pps: CGFloat
    var onEdit: () -> Void = {}
    @State private var drag: CGSize = .zero

    private var baseX: CGFloat { CGFloat(point.time) * pps }
    private var baseY: CGFloat {
        let t = (point.value - range.lowerBound) / (range.upperBound - range.lowerBound)
        return height - CGFloat(t) * height
    }

    var body: some View {
        Circle()
            .fill(Color.accentColor)
            .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 1))
            .frame(width: 11, height: 11)
            .position(x: baseX + drag.width, y: baseY + drag.height)
            .gesture(
                DragGesture()
                    .onChanged { drag = $0.translation }
                    .onEnded { value in
                        let newTime = max(0, Double((baseX + value.translation.width) / pps))
                        let yy = baseY + value.translation.height
                        let t = Float(1 - max(0, min(height, yy)) / height)
                        let newValue = range.lowerBound + t * (range.upperBound - range.lowerBound)
                        onEdit()
                        project.moveAutomationPoint(point, track, lane, time: newTime, value: newValue)
                        drag = .zero
                    }
            )
            .contextMenu {
                Button(role: .destructive) {
                    onEdit()
                    project.removeAutomationPoint(point, track, lane)
                } label: {
                    Label("Delete Point", systemImage: "trash")
                }
            }
    }
}
