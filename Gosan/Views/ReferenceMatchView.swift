import SwiftUI

/// E3 · Reference Match Meter — how close is your mix to a track you love?
/// One row per measured dimension, each with a score bar and a concrete tip.
/// An off row offers one button when an existing project action can close that gap.
struct ReferenceMatchView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var project: ProjectStore
    /// Master EQ when this sheet opened. The balance button aims at this baseline
    /// plus the displayed gap, so another tap lands on the same gains.
    @State private var eqAtOpen: (low: Float, mid: Float, high: Float)?
    @State private var applied: Set<String> = []
    let result: ReferenceMatchResult

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "scope").font(.title3)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Reference Match").font(.headline)
                    Text("vs \(result.referenceName)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(Int((result.overall * 100).rounded()))%")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .foregroundStyle(color(for: result.overall))
                    Text("match").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding([.horizontal, .top], 18)
            .padding(.bottom, 12)

            Divider()

            VStack(spacing: 14) {
                ForEach(result.dimensions) { dim in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(dim.name).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("you \(dim.yours)").font(.caption).foregroundStyle(.primary)
                            Text("·").foregroundStyle(.secondary)
                            Text("ref \(dim.reference)").font(.caption).foregroundStyle(.secondary)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.quaternary)
                                Capsule()
                                    .fill(color(for: dim.score))
                                    .frame(width: max(6, geo.size.width * dim.score))
                            }
                        }
                        .frame(height: 6)
                        if let tip = dim.tip {
                            Label(tip, systemImage: "lightbulb")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let action = matchAction(for: dim) {
                            Button(action.title) {
                                action.apply()
                                applied.insert(dim.name)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(applied.contains(dim.name))
                            .help(action.help)
                        }
                    }
                }
            }
            .padding(18)

            Divider()

            HStack {
                Text("Measured from your current mix — re-run after changes.")
                    .font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 470)
        .onAppear {
            if eqAtOpen == nil {
                eqAtOpen = (project.masterEqLow, project.masterEqMid, project.masterEqHigh)
            }
        }
    }

    private func color(for score: Double) -> Color {
        score >= 0.8 ? .green : score >= 0.55 ? .orange : .red
    }

    /// A button for a row that is off, when the sheet already has a number an existing method can apply.
    private func matchAction(for dim: MatchDimension) -> MatchAction? {
        guard dim.tip != nil else { return nil }
        switch dim.name {
        case "Tempo":
            guard let bpm = referenceBPM(in: dim.reference) else { return nil }
            return MatchAction(title: "Set tempo to \(Int(bpm.rounded())) BPM",
                               help: "Set the project tempo to the reference") {
                project.setTempo(bpm)
            }
        case "Balance (L\u{00B7}M\u{00B7}H)":
            guard let yours = bandShares(dim.yours), let reference = bandShares(dim.reference) else { return nil }
            return MatchAction(title: "Match master EQ",
                               help: "Shift the master EQ toward the reference low, mid, and high balance") {
                applyBalance(yours: yours, reference: reference)
            }
        default:
            return nil
        }
    }

    private func applyBalance(yours: (low: Float, mid: Float, high: Float),
                              reference: (low: Float, mid: Float, high: Float)) {
        let base = eqAtOpen ?? (low: project.masterEqLow, mid: project.masterEqMid, high: project.masterEqHigh)
        project.setMasterEQ(
            low: matchedGain(base.low, from: yours.low, to: reference.low),
            mid: matchedGain(base.mid, from: yours.mid, to: reference.mid),
            high: matchedGain(base.high, from: yours.high, to: reference.high))
    }

    /// Reference tempo as shown, limited to the range `setTempo` keeps (30…300 BPM).
    private func referenceBPM(in label: String) -> Double? {
        guard let raw = label.split(separator: " ").first, let bpm = Double(raw),
              (30...300).contains(bpm) else { return nil }
        return bpm
    }

    /// "40 · 45 · 15 %" → energy shares in 0…1, matching the balance row.
    private func bandShares(_ label: String) -> (low: Float, mid: Float, high: Float)? {
        let parts = label
            .replacingOccurrences(of: "%", with: "")
            .split(separator: "\u{00B7}")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 3,
              let low = Float(parts[0]), let mid = Float(parts[1]), let high = Float(parts[2])
        else { return nil }
        return (low / 100, mid / 100, high / 100)
    }

    /// Energy shares are power. `setMasterEQ` takes dB, so each band moves by
    /// 10·log10(reference / yours) from the EQ at open, clamped to the mixer’s −12…12.
    private func matchedGain(_ current: Float, from yours: Float, to reference: Float) -> Float {
        let floor: Float = 0.005
        let ratio = Double(max(reference, floor) / max(yours, floor))
        let db = 10.0 * log10(ratio)
        return min(12, max(-12, current + Float(db)))
    }
}

private struct MatchAction {
    let title: String
    let help: String
    let apply: () -> Void

    init(title: String, help: String, apply: @escaping () -> Void) {
        self.title = title
        self.help = help
        self.apply = apply
    }
}
