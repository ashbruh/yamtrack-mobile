import SwiftUI

struct SeasonDetailView: View {
    @Environment(AppModel.self) private var model
    let ref: MediaRef
    let seasonNumber: Int

    @State private var season: SeasonDetail?
    @State private var error: Error?
    @State private var busyEpisodes: Set<Int> = []
    @State private var showEditor = false
    @State private var expanded: Set<Int> = []
    @State private var datePickerEpisode: EpisodeInfo?
    @State private var showLists = false
    @State private var working = false
    @State private var hideWatched = false

    private var entry: MediaEntry? { season?.entries.first }
    private var showRef: MediaRef {
        MediaRef(source: ref.source, mediaType: .tv, mediaId: ref.mediaId,
                 title: season?.tvTitle ?? ref.title, image: season?.tvImage ?? ref.image)
    }

    private var seasonRef: MediaRef {
        MediaRef(source: ref.source, mediaType: .tv, mediaId: ref.mediaId, title: ref.title, image: ref.image, seasonNumber: seasonNumber)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                DetailHero(title: season?.seasonTitle ?? "Season \(seasonNumber)",
                           image: season?.image ?? ref.image,
                           type: .tv,
                           subtitle: subtitle,
                           genres: [],
                           score: season?.score,
                           scoreCount: season?.scoreCount,
                           topContent: season?.tvTitle ?? ref.title,
                           onTopContentTap: { model.show(.media(showRef)) })

                if let season {
                    VStack(alignment: .leading, spacing: 20) {
                        seasonSwitcher(season)
                        trackingCard(season)
                        if let synopsis = season.synopsis, !synopsis.isEmpty {
                            Text(synopsis).font(.callout).foregroundStyle(.secondary)
                        }
                        episodesSection(season)
                    }
                    .padding(.horizontal)
                } else if let error {
                    ErrorStateView(error: error) { Task { await load() } }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(.bottom, 32)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showLists = true } label: { Image(systemName: "text.badge.plus") }
                Menu {
                    Button { model.show(.media(showRef)) } label: {
                        Label("Show Details", systemImage: "tv")
                    }
                    if entry != nil {
                        Button { showEditor = true } label: { Label("Edit Season Tracking", systemImage: "pencil") }
                        Button { model.open(.history(seasonRef, .season)) } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                    }
                    Toggle(isOn: $hideWatched) { Label("Hide Watched Episodes", systemImage: "eye.slash") }
                    Button { Task { await sync() } } label: { Label("Refresh Metadata", systemImage: "arrow.triangle.2.circlepath") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .task { await load() }
        .refreshable { await finishing { await load() } }
        .onChange(of: model.dataVersion) { Task { await load() } }
        .sheet(isPresented: $showEditor) {
            TrackEditorSheet(type: .season, source: ref.source, mediaId: ref.mediaId, seasonNumber: seasonNumber,
                             title: "\(season?.tvTitle ?? ref.title ?? "") · Season \(seasonNumber)",
                             maxProgress: season?.maxProgress, entry: entry, newEntry: false, initialStatus: nil)
        }
        .sheet(isPresented: $showLists) { ListsPickerSheet(ref: seasonRef) }
        .sheet(item: $datePickerEpisode) { episode in
            WatchDateSheet(episode: episode) { date in
                Task { await watch(episode, date: date) }
            }
            .presentationDetents([.medium])
        }
    }

    private var subtitle: String {
        guard let season else { return "" }
        var parts: [String] = []
        if let first = season.details?["firstAirDate"]?.displayString ?? season.details?["first_air_date"]?.displayString {
            parts.append(String(first.prefix(4)))
        }
        parts.append("\(season.episodes.count) episodes")
        if let runtime = season.details?["runtime"]?.displayString { parts.append(runtime) }
        return parts.joined(separator: " · ")
    }

    // MARK: Sections

    @ViewBuilder
    private func seasonSwitcher(_ season: SeasonDetail) -> some View {
        if let count = season.seasonCount, count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(1...count, id: \.self) { n in
                        Button {
                            guard n != seasonNumber else { return }
                            Haptics.selection()
                            model.replaceTop(with: .season(ref, n))
                        } label: {
                            Text("S\(n)")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .foregroundStyle(n == seasonNumber ? .white : .primary)
                                .background(n == seasonNumber ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(Color(uiColor: .tertiarySystemFill)), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func trackingCard(_ season: SeasonDetail) -> some View {
        let watched = season.episodes.filter(\.isWatched).count
        let aired = season.episodes.filter(\.hasAired).count
        let total = season.episodes.count
        let nextUp = season.episodes.first { !$0.isWatched && $0.hasAired }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                if let entry { StatusBadge(status: entry.status, type: .season) }
                else { Text("Not tracking this season").font(.subheadline).foregroundStyle(.secondary) }
                Spacer()
                if let score = entry?.score { ScoreBadge(score: score) }
                Button(entry == nil ? "Track" : "Edit") { showEditor = true }.font(.subheadline.weight(.semibold))
            }
            HStack(spacing: 10) {
                ProgressBar(fraction: total > 0 ? Double(watched) / Double(total) : 0, tint: .blue, height: 6)
                Text("\(watched)/\(total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if aired < total {
                Text("\(total - aired) episode\(total - aired == 1 ? "" : "s") still to air")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if let nextUp {
                    Button { Task { await watch(nextUp) } } label: {
                        Label("Watch E\(nextUp.episodeNumber)", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(working)
                }
                if watched < aired {
                    Button { Task { await markAllAired(season) } } label: {
                        Label("All Aired", systemImage: "checkmark.circle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(working)
                }
            }
        }
        .cardStyle()
    }

    private func episodesSection(_ season: SeasonDetail) -> some View {
        let episodes = hideWatched ? season.episodes.filter { !$0.isWatched } : season.episodes
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Episodes", subtitle: hideWatched ? "Hiding watched" : nil)
            LazyVStack(spacing: 10) {
                ForEach(episodes) { episode in
                    EpisodeRow(episode: episode,
                               isBusy: busyEpisodes.contains(episode.episodeNumber),
                               isExpanded: expanded.contains(episode.episodeNumber)) {
                        Task { await toggle(episode) }
                    }
                    .onTapGesture {
                        model.show(.episode(showRef, season: seasonNumber, episode: episode.episodeNumber))
                    }
                    .contextMenu { menu(for: episode) }
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for episode: EpisodeInfo) -> some View {
        Button { model.show(.episode(showRef, season: seasonNumber, episode: episode.episodeNumber)) } label: {
            Label("Episode Details", systemImage: "info.circle")
        }
        if episode.isWatched {
            Button { Task { await watch(episode) } } label: { Label("Watch Again", systemImage: "repeat") }
            Button(role: .destructive) { Task { await unwatch(episode) } } label: { Label("Mark Unwatched", systemImage: "eye.slash") }
        } else {
            Button { Task { await watch(episode) } } label: { Label("Mark Watched", systemImage: "checkmark.circle") }
            Button { Task { await watch(episode, upTo: true) } } label: { Label("Mark Watched Up to Here", systemImage: "checkmark.circle.badge.questionmark") }
        }
        Button { datePickerEpisode = episode } label: { Label("Watched On…", systemImage: "calendar") }
        if episode.history.count > 0 {
            Section("Watch History") {
                ForEach(episode.history) { watch in
                    Button(role: .destructive) { Task { await deleteWatch(watch) } } label: {
                        Label("Remove \(watch.endDate?.formatted(date: .abbreviated, time: .shortened) ?? "watch")", systemImage: "trash")
                    }
                }
            }
        }
    }

    // MARK: Actions

    private func load() async {
        guard let api = model.api else { return }
        do {
            let s = try await api.season(source: ref.source, mediaId: ref.mediaId, number: seasonNumber)
            withAnimation(.easeOut(duration: 0.25)) { season = s }
            error = nil
        } catch is CancellationError {
        } catch {
            if season == nil { self.error = error } else { model.show(error: error) }
        }
    }

    private func toggle(_ episode: EpisodeInfo) async {
        if episode.isWatched { await unwatch(episode) } else { await watch(episode) }
    }

    private func watch(_ episode: EpisodeInfo, date: Date? = nil, upTo: Bool = false) async {
        guard let api = model.api else { return }
        busyEpisodes.insert(episode.episodeNumber)
        defer { busyEpisodes.remove(episode.episodeNumber) }
        do {
            let r = try await api.watchEpisode(source: ref.source, mediaId: ref.mediaId, season: seasonNumber,
                                               episode: episode.episodeNumber, date: date, upTo: upTo)
            Haptics.success()
            model.didMutate(messages: r.messages)
        } catch {
            Haptics.error()
            model.show(error: error)
        }
    }

    private func unwatch(_ episode: EpisodeInfo) async {
        guard let api = model.api else { return }
        busyEpisodes.insert(episode.episodeNumber)
        defer { busyEpisodes.remove(episode.episodeNumber) }
        do {
            let r = try await api.unwatchEpisode(source: ref.source, mediaId: ref.mediaId, season: seasonNumber, episode: episode.episodeNumber)
            Haptics.tap()
            model.didMutate(messages: r.messages)
        } catch {
            model.show(error: error)
        }
    }

    private func deleteWatch(_ watch: EpisodeWatch) async {
        guard let api = model.api else { return }
        do {
            let r = try await api.deleteWatch(source: ref.source, mediaId: ref.mediaId, season: seasonNumber, episode: watch.episodeNumber ?? 0, watchId: watch.id)
            model.didMutate(messages: r.messages)
        } catch { model.show(error: error) }
    }

    private func markAllAired(_ season: SeasonDetail) async {
        guard let api = model.api, let last = season.episodes.last(where: \.hasAired) else { return }
        working = true
        defer { working = false }
        do {
            let r = try await api.watchEpisode(source: ref.source, mediaId: ref.mediaId, season: seasonNumber,
                                               episode: last.episodeNumber, upTo: true)
            Haptics.success()
            model.show(.success, "Marked all aired episodes watched")
            model.didMutate(messages: r.messages)
        } catch { model.show(error: error) }
    }

    private func sync() async {
        guard let api = model.api else { return }
        do {
            _ = try await api.sync(seasonRef)
            model.show(.success, "Metadata refreshed")
            await load()
        } catch { model.show(error: error) }
    }
}

struct EpisodeRow: View {
    let episode: EpisodeInfo
    let isBusy: Bool
    let isExpanded: Bool
    var onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                StillView(url: URL.poster(episode.image))
                    .frame(width: 120)
                    .overlay(alignment: .topLeading) {
                        Text("E\(episode.episodeNumber)")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: Capsule())
                            .foregroundStyle(.white)
                            .padding(5)
                    }
                    .opacity(episode.hasAired ? 1 : 0.6)
                VStack(alignment: .leading, spacing: 4) {
                    Text(episode.title ?? "Episode \(episode.episodeNumber)")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(airText).font(.caption).foregroundStyle(episode.hasAired ? Color.secondary : Color.orange)
                    HStack(spacing: 6) {
                        if let rt = episode.runtime, !rt.isEmpty, rt != "Unknown runtime" { Text(rt) }
                        if episode.history.count > 1 {
                            Label("\(episode.history.count)×", systemImage: "repeat")
                        }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(action: onToggle) {
                    ZStack {
                        if isBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: episode.isWatched ? "checkmark.circle.fill" : "circle")
                                .font(.title2)
                                .foregroundStyle(episode.isWatched ? Color.green : Color.secondary.opacity(0.6))
                                .symbolEffect(.bounce, value: episode.isWatched)
                        }
                    }
                    .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel(episode.isWatched ? "Mark unwatched" : "Mark watched")
            }
            if isExpanded, let overview = episode.overview, !overview.isEmpty {
                Text(overview).font(.callout).foregroundStyle(.secondary)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if isExpanded, let last = episode.history.first?.endDate {
                Label("Watched \(last.formatted(date: .abbreviated, time: .shortened))", systemImage: "checkmark")
                    .font(.caption).foregroundStyle(.green)
            }
        }
        .cardStyle(padding: 10)
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }

    private var airText: String {
        if let e = episode.airDatetime, !e.dateUnknown {
            if episode.hasAired {
                return e.timeUnknown ? "Aired \(e.datetime.formatted(date: .abbreviated, time: .omitted))"
                    : "Aired \(e.datetime.formatted(date: .abbreviated, time: .shortened))"
            }
            return "\(Formatters.airTime(e)) · \(Formatters.countdown(to: e.datetime, timeUnknown: e.timeUnknown))"
        }
        if let date = episode.airMoment {
            return episode.hasAired ? "Aired \(date.formatted(date: .abbreviated, time: .omitted))"
                : "Airs \(date.formatted(date: .abbreviated, time: .omitted))"
        }
        return "Air date TBA"
    }
}

struct WatchDateSheet: View {
    @Environment(\.dismiss) private var dismiss
    let episode: EpisodeInfo
    var onSave: (Date) -> Void
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Watched", selection: $date, in: ...Date())
                    .datePickerStyle(.graphical)
            }
            .navigationTitle("E\(episode.episodeNumber) Watched On")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(date); dismiss() }.fontWeight(.semibold)
                }
            }
        }
    }
}
