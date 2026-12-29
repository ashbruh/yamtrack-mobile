import SwiftUI
import Charts

struct StatisticsView: View {
    @Environment(AppModel.self) private var model

    enum Range: String, CaseIterable, Identifiable {
        case month = "30 Days", year = "This Year", twelve = "12 Months", all = "All Time"
        var id: String { rawValue }

        var dates: (Date?, Date?) {
            let now = Date()
            let cal = Calendar.current
            switch self {
            case .month: return (cal.date(byAdding: .day, value: -30, to: now), now)
            case .year: return (cal.date(from: cal.dateComponents([.year], from: now)), now)
            case .twelve: return (cal.date(byAdding: .year, value: -1, to: now), now)
            case .all: return (nil, nil)
            }
        }
    }

    @State private var range: Range = .all
    @State private var stats: StatisticsResponse?
    @State private var error: Error?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Picker("Range", selection: $range) {
                    ForEach(Range.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                if let stats {
                    overview(stats)
                    consumption(stats)
                    statusChart(stats)
                    scoreChart(stats)
                    topRated(stats)
                } else if let error {
                    ErrorStateView(error: error) { Task { await load() } }
                } else {
                    LoadingView().padding(.top, 80)
                }
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Statistics")
        .task(id: range) { await load() }
        .refreshable { await finishing { await load() } }
    }

    private func load() async {
        guard let api = model.api else { return }
        let (start, end) = range.dates
        do {
            let s = try await api.statistics(start: start, end: end)
            withAnimation(.snappy) { stats = s }
            error = nil
        } catch is CancellationError {
        } catch { self.error = error }
    }

    private func overview(_ stats: StatisticsResponse) -> some View {
        let types: [MediaType] = [.tv, .movie, .anime, .manga, .game, .book, .comic, .boardgame]
        let present = types.filter { (stats.mediaCount[$0.rawValue] ?? 0) > 0 }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(stats.mediaCount["total"] ?? 0)").font(.system(size: 44, weight: .bold, design: .rounded))
                Text("titles tracked").foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], spacing: 10) {
                ForEach(present) { type in
                    VStack(alignment: .leading, spacing: 6) {
                        Image(systemName: type.symbol).foregroundStyle(type.tint).font(.title3)
                        Text("\(stats.mediaCount[type.rawValue] ?? 0)").font(.title2.weight(.bold).monospacedDigit())
                        Text(type.pluralLabel).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .cardStyle(padding: 12)
                }
            }
        }
    }

    @ViewBuilder
    private func consumption(_ stats: StatisticsResponse) -> some View {
        if !stats.consumption.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Consumed").font(.title3.weight(.bold))
                ForEach(stats.consumption, id: \.descriptor) { c in
                    HStack {
                        Image(systemName: MediaType(rawValue: c.mediaType)?.symbol ?? "circle")
                            .foregroundStyle(MediaType(rawValue: c.mediaType)?.tint ?? .accentColor)
                            .frame(width: 28)
                        Text(c.descriptor.capitalized).foregroundStyle(.secondary)
                        Spacer()
                        Text(c.value.formatted(.number.precision(.fractionLength(0...1))))
                            .font(.headline.monospacedDigit())
                    }
                    .padding(.vertical, 2)
                }
                .cardStyle(padding: 12)
            }
        }
    }

    @ViewBuilder
    private func statusChart(_ stats: StatisticsResponse) -> some View {
        let data = TrackStatus.allCases.compactMap { s -> (TrackStatus, Int)? in
            let n = stats.statusTotals[s.rawValue] ?? 0
            return n > 0 ? (s, n) : nil
        }
        if !data.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("By Status").font(.title3.weight(.bold))
                HStack(spacing: 20) {
                    Chart(data, id: \.0) { status, count in
                        SectorMark(angle: .value("Count", count), innerRadius: .ratio(0.62), angularInset: 2)
                            .foregroundStyle(status.color.gradient)
                            .cornerRadius(4)
                    }
                    .frame(width: 140, height: 140)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(data, id: \.0) { status, count in
                            HStack(spacing: 8) {
                                Circle().fill(status.color).frame(width: 10, height: 10)
                                Text(status.label).font(.subheadline)
                                Spacer()
                                Text("\(count)").font(.subheadline.weight(.semibold).monospacedDigit())
                            }
                        }
                    }
                }
                .cardStyle()
            }
        }
    }

    @ViewBuilder
    private func scoreChart(_ stats: StatisticsResponse) -> some View {
        let dist = stats.scoreDistribution
        let points: [(String, String, Int)] = dist.datasets.flatMap { ds in
            zip(dist.labels, ds.data).map { (label, value) in (label, ds.label, value) }
        }
        if (dist.totalScored ?? 0) > 0 {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Scores").font(.title3.weight(.bold))
                    Spacer()
                    if let avg = dist.average {
                        Text("Avg \(avg.formatted(.number.precision(.fractionLength(1))))").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                Chart(Array(points.enumerated()), id: \.offset) { _, point in
                    BarMark(x: .value("Score", point.0), y: .value("Count", point.2))
                        .foregroundStyle(by: .value("Type", point.1))
                        .cornerRadius(3)
                }
                .frame(height: 180)
                .chartLegend(position: .bottom)
                .cardStyle()
            }
        }
    }

    @ViewBuilder
    private func topRated(_ stats: StatisticsResponse) -> some View {
        if !stats.topRated.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Top Rated").font(.title3.weight(.bold))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(stats.topRated, id: \.item.id) { top in
                            Button { model.open(.media(top.item.ref)) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    PosterView(url: top.item.imageURL, width: 100, symbol: top.mediaType.symbol)
                                        .overlay(alignment: .bottomTrailing) {
                                            if let s = top.score {
                                                ScoreBadge(score: s)
                                                    .padding(.horizontal, 6).padding(.vertical, 3)
                                                    .background(.ultraThinMaterial, in: Capsule())
                                                    .padding(4)
                                            }
                                        }
                                    Text(top.item.displayTitle).font(.caption.weight(.semibold)).lineLimit(2).frame(width: 100, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
    }
}
