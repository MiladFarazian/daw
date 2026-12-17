import Foundation

/// Expand a sketch form of (section, bars) into the chord-degree bar list Song
/// Starter plays: one degree per bar, in section order.
///
/// A section's chord degrees are the ones `startFullSong` already plays across
/// its laid-out length — `degrees[bar % degrees.count]` for `bar` in
/// `0..<section.bars`. `SongSection.layout` walks those same `section.bars`.
/// The requested length tiles that pattern. Extra bars repeat the section's
/// chord degrees from the start of the pattern; a shorter length keeps the prefix.
///
/// `startFullSong` takes only a vibe and always arranges `SongSection.defaultForm`,
/// so it has no per-section length. This list is the `degrees` array the sketch
/// path already passes on the vibe (`startSong` writes one bar per degree).
func expandSectionLengths(_ form: [(section: SongSection, bars: Int)], degrees: [Int]) -> [Int] {
    guard !degrees.isEmpty else { return [] }
    var out: [Int] = []
    for item in form {
        let requested = max(0, item.bars)
        guard requested > 0 else { continue }
        let laidOut = max(0, item.section.bars)
        let patternCount = laidOut > 0 ? laidOut : degrees.count
        for bar in 0..<requested {
            out.append(degrees[(bar % patternCount) % degrees.count])
        }
    }
    return out
}

/// A copy of `vibe` whose chord-per-bar list is `degrees`. Every other vibe
/// setting (tempo, mode, drums, bass, melody) stays put.
func replacingDegrees(_ vibe: SongVibe, with degrees: [Int]) -> SongVibe {
    SongVibe(id: vibe.id, name: vibe.name, blurb: vibe.blurb, minor: vibe.minor,
             degrees: degrees, tempo: vibe.tempo, drumStyle: vibe.drumStyle,
             complexity: vibe.complexity, swing: vibe.swing, bassPattern: vibe.bassPattern,
             melodyDensity: vibe.melodyDensity, melodyMotion: vibe.melodyMotion,
             styleTags: vibe.styleTags)
}
