import SwiftUI

/// A/B single-elimination bracket over the current Suno candidates.
/// Each head-to-head pick trains the Taste Profile; the last one standing
/// is the champion, which the user adds to the timeline.
///
/// With more than two entrants the session names the round, who is still in,
/// and the taste rank or nudge the project already computed.
struct TournamentView: View {
    @EnvironmentObject var project: ProjectStore
    @EnvironmentObject var preview: PreviewPlayer
    @EnvironmentObject var taste: TasteEngine
    @Environment(\.dismiss) private var dismiss

    // Snapshot of the tray on appear.
    @State private var entrants: [CandidateAsset] = []

    // Bracket state.
    @State private var queue: [CandidateAsset] = []
    @State private var winners: [CandidateAsset] = []
    @State private var round: Int = 1
    @State private var comparisons: Int = 0

    // Champion screen state.
    @State private var champion: CandidateAsset? = nil
    @State private var splitToggle: Bool = false

    /// Where someone who is still in the tournament sits this round.
    private enum FieldRole {
        case listening
        case advanced
        case waiting
        case bye

        var label: String {
            switch self {
            case .listening: return "listening"
            case .advanced: return "advanced"
            case .waiting: return "up next"
            case .bye: return "stays in"
            }
        }
    }

    private struct FieldMember: Identifiable {
        let candidate: CandidateAsset
        let role: FieldRole
        var id: String { candidate.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header bar
            HStack {
                Label("Taste Tournament", systemImage: "trophy").font(.headline)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            if entrants.count < 2 {
                emptyState
            } else if let champ = champion {
                championScreen(champ)
            } else if queue.count >= 2 {
                matchScreen
            } else {
                // Should never happen when setup is correct, but guard anyway.
                emptyState
            }
        }
        .frame(width: 560)
        .onAppear {
            entrants = project.candidates
            if entrants.count >= 2 {
                startRound(entrants)
            }
        }
        .onDisappear {
            preview.stop()
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "trophy")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.secondary)

            if entrants.count >= 2 {
                Text("Nothing left to compare.")
                    .font(.headline)
                Text("Close this and open Taste Tournament again.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else if let waiting = entrants.first {
                Text("Generate one more variant.")
                    .font(.headline)
                Text("“\(waiting.title)” is in the tray. Close this, generate another take, then open Taste Tournament to pick a winner.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Text("Generate at least two variants.")
                    .font(.headline)
                Text("Close this, generate the takes, then open Taste Tournament to listen and pick a winner.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Button("Close") { dismiss() }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(32)
    }

    // MARK: - Match screen

    /// This pick crowns the champion: nothing else is waiting or already through.
    private var isDecidingChampion: Bool {
        queue.count == 2 && winners.isEmpty
    }

    private var pickButtonTitle: String {
        isDecidingChampion ? "Keep" : "Pick this one"
    }

    private var pickButtonHelp: String {
        if isDecidingChampion {
            return "This take wins. The other drops out, then add the winner to the timeline."
        }
        return "This take stays in. The other is out of the tournament."
    }

    private var matchScreen: some View {
        let a = queue[0]
        let b = queue[1]

        return VStack(spacing: 16) {
            sessionHeader(a, b)

            HStack(alignment: .top, spacing: 0) {
                candidateCard(a, actionTitle: pickButtonTitle, actionHelp: pickButtonHelp) {
                    pick(winner: a, loser: b)
                }

                Text("vs")
                    .font(.title3.weight(.light))
                    .foregroundStyle(.secondary)
                    .frame(width: 40)
                    .padding(.top, 28)

                candidateCard(b, actionTitle: pickButtonTitle, actionHelp: pickButtonHelp) {
                    pick(winner: b, loser: a)
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 20)
    }

    private func sessionHeader(_ a: CandidateAsset, _ b: CandidateAsset) -> some View {
        VStack(spacing: 8) {
            Text(roundTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)

            Text(roundGuidance)
                .font(.callout)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)

            if entrants.count > 2 {
                stillInRow
            }

            if pairRankLine(a, b) != nil || !project.lastNudge.isEmpty {
                rankReason(a, b)
            }
        }
        .padding(.horizontal, 20)
    }

    /// "Round 2 of 3" for a real bracket. A two-candidate session is just the final.
    private var roundTitle: String {
        if entrants.count <= 2 { return "Final" }
        return "Round \(round) of \(totalRounds)"
    }

    private var roundGuidance: String {
        if entrants.count <= 2 {
            return "Listen to both, then keep one. Add the winner to the timeline on the next screen."
        }
        if isDecidingChampion {
            return "Listen, then keep one. Add the winner to the timeline on the next screen."
        }
        let left = matchesLeftThisRound()
        if left <= 1 {
            return "Last match this round. Pick the one that stays in. The other is out."
        }
        return "\(left) matches this round. Pick the one that stays in. The other is out."
    }

    /// Single-elimination depth. Each round keeps ceil(n/2), bye included when n is odd.
    private var totalRounds: Int {
        var remaining = entrants.count
        var rounds = 0
        while remaining > 1 {
            rounds += 1
            remaining = (remaining + 1) / 2
        }
        return max(rounds, 1)
    }

    // MARK: - Who is still in

    /// Advanced picks, then the rest of the queue. The tail of an odd queue has a bye.
    private var fieldMembers: [FieldMember] {
        var members = winners.map { FieldMember(candidate: $0, role: .advanced) }
        let byeIndex: Int? = (queue.count >= 3 && queue.count % 2 == 1) ? queue.count - 1 : nil
        for (index, candidate) in queue.enumerated() {
            let role: FieldRole
            if index < 2 {
                role = .listening
            } else if index == byeIndex {
                role = .bye
            } else {
                role = .waiting
            }
            members.append(FieldMember(candidate: candidate, role: role))
        }
        return members
    }

    private var stillInRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Still in")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(fieldMembers) { member in
                        fieldChip(member)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fieldChip(_ member: FieldMember) -> some View {
        let listening = member.role == .listening
        return HStack(spacing: 4) {
            Text(member.candidate.title)
                .lineLimit(1)
                .frame(maxWidth: 140, alignment: .leading)
            Text(member.role.label)
                .foregroundStyle(.secondary)
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(listening ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.06))
        )
        .foregroundStyle(listening ? Color.accentColor : Color.primary)
    }

    // MARK: - Why this pair

    /// Tray order and prompt nudge already on the project. No new ranking.
    @ViewBuilder
    private func rankReason(_ a: CandidateAsset, _ b: CandidateAsset) -> some View {
        let ranked = pairRankLine(a, b)
        let nudge = project.lastNudge
        if ranked != nil || !nudge.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if let ranked {
                    tasteLine(ranked)
                }
                if !nudge.isEmpty {
                    tasteLine("Nudged toward: \(nudge.joined(separator: ", "))")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Relative order in the snapshot ProjectStore sorted when `candidatesRanked` is set.
    private func pairRankLine(_ a: CandidateAsset, _ b: CandidateAsset) -> String? {
        guard project.candidatesRanked else { return nil }
        guard let ia = entrants.firstIndex(where: { $0.id == a.id }),
              let ib = entrants.firstIndex(where: { $0.id == b.id }),
              ia != ib else {
            return "Ranked by your taste — best match first."
        }
        let leader = ia < ib ? a.title : b.title
        let trailer = ia < ib ? b.title : a.title
        if leader == trailer {
            return "Ranked by your taste — best match first."
        }
        return "Ranked by your taste — \(leader) ahead of \(trailer)."
    }

    private func tasteLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "wand.and.stars")
            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(.tint)
    }

    private func candidateCard(
        _ candidate: CandidateAsset,
        actionTitle: String,
        actionHelp: String,
        onPick: @escaping () -> Void
    ) -> some View {
        let isPlaying = preview.playingID == candidate.id

        return VStack(spacing: 12) {
            // Play/stop button
            Button {
                preview.toggle(id: candidate.id, url: candidate.asset.url)
            } label: {
                Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(isPlaying ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.plain)

            // Title + duration
            VStack(spacing: 3) {
                Text(candidate.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text(timecode(candidate.asset.duration))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button(actionTitle) { onPick() }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .help(actionHelp)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }

    // MARK: - Champion screen

    private func championScreen(_ champ: CandidateAsset) -> some View {
        let isPlaying = preview.playingID == champ.id

        return VStack(spacing: 18) {
            Text("Your pick")
                .font(.title2.weight(.semibold))

            VStack(spacing: 10) {
                Button {
                    preview.toggle(id: champ.id, url: champ.asset.url)
                } label: {
                    Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(isPlaying ? Color.accentColor : Color.primary)
                }
                .buttonStyle(.plain)

                Text(champ.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Text(timecode(champ.asset.duration))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .padding(.horizontal, 24)

            Text("Trained your taste from \(comparisons) comparison\(comparisons == 1 ? "" : "s").")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("Add it to the timeline, or close to leave it in the tray.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Toggle("Split into stems (separate tracks)", isOn: $splitToggle)
                .font(.callout)

            HStack(spacing: 12) {
                Button {
                    project.concludeTournament(champion: champ, asStems: splitToggle)
                    dismiss()
                } label: {
                    Label("Add to timeline", systemImage: "plus.rectangle.on.rectangle")
                }
                .buttonStyle(.borderedProminent)

                Button("Close") { dismiss() }
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(24)
    }

    // MARK: - Bracket logic

    /// Number of complete matches left this round (including the current one).
    private func matchesLeftThisRound() -> Int {
        (queue.count) / 2
    }

    private func startRound(_ pool: [CandidateAsset]) {
        queue = pool
        winners = []
    }

    private func pick(winner: CandidateAsset, loser: CandidateAsset) {
        project.recordTournamentPick(winner: winner, loser: loser)
        // Eliminate the loser from the tray immediately — its comparison signal is already
        // recorded, so it can't be re-added later at full +1.0 taste weight, and reopening
        // the tournament won't replay this matchup (the local bracket runs off `queue`/
        // `winners`/`entrants`, which are untouched by mutating project.candidates here).
        project.removeCandidate(loser)
        comparisons += 1
        preview.stop()

        // Remove this match from the queue.
        queue.removeFirst(2)
        winners.append(winner)

        // Odd bye: if one entrant is stranded, advance it automatically.
        if queue.count == 1 {
            winners.append(queue.removeFirst())
        }

        // Round over?
        if queue.isEmpty {
            if winners.count == 1 {
                // We have a champion.
                champion = winners[0]
            } else {
                // Start the next round.
                round += 1
                startRound(winners)
            }
        }
    }
}
