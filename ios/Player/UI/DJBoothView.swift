import SwiftUI

/// What the DJ will do next and when: both decks, the move, the countdown and the plan step by step.
struct DJBoothView: View {
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var clock: PlaybackClock
    @EnvironmentObject var settings: Settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Picker("Transitions", selection: $settings.transition) {
                        ForEach(TransitionMode.allCases) { m in Text(m.title).tag(m) }
                    }
                    .pickerStyle(.segmented)

                    if settings.transition == .dj {
                        VStack(alignment: .leading, spacing: 6) {
                            Picker("DJ style", selection: $settings.djStyle) {
                                ForEach(DJStyle.allCases) { s in Text(s.title).tag(s) }
                            }
                            .pickerStyle(.segmented)
                            Text(settings.djStyle.blurb).font(.caption).foregroundStyle(Theme.text2)
                        }
                    }

                    HStack(spacing: 10) {
                        DeckCard(label: "NOW", track: player.current, analysis: player.analysisNow, tint: Theme.accent)
                        DeckCard(label: "NEXT", track: player.nextTrack, analysis: player.analysisNext, tint: Theme.accent2)
                    }

                    mixCard

                    if let a = player.analysisNow, !a.energy.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("NOW · ENERGY").font(.caption2.weight(.bold)).foregroundStyle(Theme.text2)
                            EnergyView(analysis: a, duration: player.duration, position: clock.position,
                                       region: player.plan.map { ($0.mixStart, $0.mixEnd + $0.tail) }, tint: Theme.accent)
                                .frame(height: 70)
                        }
                    }
                    if let b = player.analysisNext, !b.energy.isEmpty, let p = player.plan {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("NEXT · ENERGY").font(.caption2.weight(.bold)).foregroundStyle(Theme.text2)
                            EnergyView(analysis: b, duration: b.duration, position: nil,
                                       region: (p.bStart, p.bStart + max(0.5, (p.overlap - p.bEntryOffset) * p.rate)), tint: Theme.accent2)
                                .frame(height: 70)
                        }
                    }

                    if let d = player.djOrdering {
                        HStack { ProgressView(); Text(d).font(.footnote).foregroundStyle(Theme.text2) }
                    }
                    Button {
                        Task { await player.djOrderQueue() }
                    } label: {
                        Label("Put the queue in DJ order", systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(Theme.card2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .disabled(player.djOrdering != nil)
                    Text("DJ order measures the songs coming up and sorts them so tempos step smoothly, keys fit and the energy builds.")
                        .font(.caption).foregroundStyle(Theme.text3)
                }
                .padding()
            }
            .background(Theme.bg)
            .navigationTitle("DJ Booth")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    @ViewBuilder private var mixCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let m = player.mixing {
                Label("Mixing now", systemImage: "dot.radiowaves.left.and.right").font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
                Text(m.label).font(.title3.bold())
                steps(m.steps)
            } else if let p = player.plan {
                HStack {
                    Label("NEXT MIX", systemImage: p.icon).font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
                    Spacer()
                    if player.mixing == nil, case let c = max(0, p.mixStart - clock.position) {
                        Text("in \(formatTime(c))").font(.callout.monospacedDigit().weight(.semibold))
                    }
                }
                Text(p.label).font(.title3.bold())
                HStack(spacing: 14) {
                    if let a = p.bpmA, let b = p.bpmB {
                        stat("Tempo", "\(Int(a.rounded())) → \(Int(b.rounded()))" + (p.tempoText.map { " (\($0))" } ?? ""))
                    }
                    if let ka = p.keyA, let kb = p.keyB {
                        stat("Keys", "\(ka) → \(kb)" + ((p.keyFit ?? 0) >= 0.85 ? " ✓" : ""))
                    }
                    stat("Length", p.overlap < 1 ? "instant" : "\(Int(p.overlap.rounded())) s")
                }
                steps(p.steps)
                HStack(spacing: 10) {
                    Button { player.mixNow() } label: {
                        Label("Mix now", systemImage: "forward.end.fill")
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    Button { player.tryAnotherMix() } label: {
                        Label("Try another move", systemImage: "shuffle")
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(Theme.card2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .disabled(player.plans.count < 2)
                }
                .font(.subheadline.weight(.semibold))
                if player.plans.count > 1 {
                    Text("Idea \(player.planIndex + 1) of \(player.plans.count)").font(.caption2).foregroundStyle(Theme.text3)
                }
            } else if player.nextTrack != nil {
                HStack { ProgressView(); Text("Listening to the next song…").foregroundStyle(Theme.text2) }
            } else {
                Text("Nothing queued after this song.").foregroundStyle(Theme.text2)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(Theme.text3)
            Text(value).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private func steps(_ list: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(list.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(i + 1)").font(.caption.weight(.bold)).frame(width: 20, height: 20)
                        .background(Theme.accent.opacity(0.25), in: Circle())
                    Text(s).font(.subheadline).foregroundStyle(.white.opacity(0.9))
                }
            }
        }
    }
}

struct DeckCard: View {
    let label: String
    let track: Track?
    let analysis: Analysis?
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.caption2.weight(.heavy)).foregroundStyle(tint)
            HStack(spacing: 8) {
                ArtworkView(thumb: track?.thumb, size: 120, corner: 6).frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track?.title ?? "—").font(.footnote.weight(.semibold)).lineLimit(1)
                    Text(track?.artist ?? "").font(.caption2).foregroundStyle(Theme.text2).lineLimit(1)
                }
            }
            HStack(spacing: 6) {
                tag(analysis?.bpm.map { String(format: "%.1f", $0) } ?? "– ", "BPM")
                tag(analysis?.key ?? "–", analysis?.keyName ?? "KEY")
                if let a = analysis { tag(String(format: "%+.0f", a.gainDB), "dB") }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func tag(_ v: String, _ unit: String) -> some View {
        VStack(spacing: 0) {
            Text(v).font(.caption.monospacedDigit().weight(.bold))
            Text(unit).font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.text3)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .background(Theme.card2, in: RoundedRectangle(cornerRadius: 6))
    }
}

/// The song's energy over time, with the mix region and the playhead
struct EnergyView: View {
    let analysis: Analysis
    let duration: Double
    let position: Double?
    let region: (Double, Double)?
    let tint: Color

    var body: some View {
        Canvas { ctx, size in
            let e = analysis.energy
            guard !e.isEmpty, duration > 0 else { return }
            let maxE = Double(e.max() ?? 0), minE = max(maxE - 40, Double(e.min() ?? -60))
            let n = 120
            let bw = size.width / CGFloat(n)
            if let r = region {
                let x0 = CGFloat(r.0 / duration) * size.width, x1 = CGFloat(r.1 / duration) * size.width
                ctx.fill(Path(CGRect(x: x0, y: 0, width: max(2, x1 - x0), height: size.height)), with: .color(tint.opacity(0.22)))
            }
            for i in 0..<n {
                let t0 = Double(i) / Double(n) * duration, t1 = Double(i + 1) / Double(n) * duration
                let v = analysis.meanEnergy(t0, t1) ?? minE
                let h = CGFloat(clamp((v - minE) / max(1, maxE - minE), 0.03, 1)) * size.height
                let rect = CGRect(x: CGFloat(i) * bw + 0.5, y: (size.height - h) / 2, width: max(1, bw - 1.5), height: h)
                let played = position.map { t1 <= $0 } ?? false
                ctx.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(played ? tint : .white.opacity(0.35)))
            }
            if let p = position {
                let x = CGFloat(p / duration) * size.width
                ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
