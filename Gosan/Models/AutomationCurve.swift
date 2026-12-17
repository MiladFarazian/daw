import Foundation

/// How a segment between two automation breakpoints is shaped when it is baked
/// into extra points. Playback stays linear between breakpoints, so a curve
/// exists only as these samples.
enum AutomationCurve: String, CaseIterable, Identifiable {
    case linear = "Linear"
    case ease = "Ease"
    case sCurve = "S-curve"

    var id: String { rawValue }
}

/// Times this close are the same breakpoint. A bake must not stack a new point
/// on one the user, or an earlier bake, already placed.
private let automationCurveTimeEpsilon: TimeInterval = 1e-6

/// Unit progress along `curve` for normalized time `t` (clamped to 0...1).
///
/// Ease is a cosine ease-in-out: slow at both breakpoints, gentle in the middle.
/// S-curve is a logistic sigmoid pinned to the ends, so it stays flatter than
/// Ease near the breakpoints and steeper through the middle.
func automationCurveProgress(_ t: Double, _ curve: AutomationCurve) -> Double {
    let x = min(1, max(0, t))
    let y: Double
    switch curve {
    case .linear:
        y = x
    case .ease:
        y = 0.5 - 0.5 * cos(x * .pi)
    case .sCurve:
        y = sCurveUnit(x)
    }
    return min(1, max(0, y))
}

/// Logistic sigmoid remapped so the ends land on 0 and 1.
private func sCurveUnit(_ t: Double) -> Double {
    let k = 12.0
    func logistic(_ u: Double) -> Double { 1 / (1 + exp(-k * (u - 0.5))) }
    let lo = logistic(0)
    let hi = logistic(1)
    let span = hi - lo
    if span == 0 { return t }
    return (logistic(t) - lo) / span
}

/// Interior breakpoints that make `curve` between the points already on a lane.
/// About eight samples per segment. Endpoints are not returned, and a time that
/// already exists (within a microsecond) is skipped. Linear returns nothing, so
/// the lane stays exactly as it was.
func automationCurvePoints(_ points: [AutomationPoint], curve: AutomationCurve,
                            samplesPerSegment: Int = 8) -> [(time: TimeInterval, value: Float)] {
    guard curve != .linear, samplesPerSegment > 0, points.count >= 2 else { return [] }
    let sorted = points.sorted { $0.time < $1.time }
    var occupied = sorted.map(\.time)
    var baked: [(time: TimeInterval, value: Float)] = []
    let divisor = Double(samplesPerSegment + 1)

    for index in 1..<sorted.count {
        let start = sorted[index - 1]
        let end = sorted[index]
        let span = end.time - start.time
        if span <= automationCurveTimeEpsilon { continue }
        let delta = end.value - start.value
        for step in 1...samplesPerSegment {
            let unit = Double(step) / divisor
            let time = start.time + span * unit
            if time <= start.time || time >= end.time { continue }
            if occupied.contains(where: { abs($0 - time) <= automationCurveTimeEpsilon }) { continue }
            let progress = automationCurveProgress(unit, curve)
            let value = start.value + delta * Float(progress)
            baked.append((time: time, value: value))
            occupied.append(time)
        }
    }
    return baked
}
