import SwiftUI

/// A single TV episode: air time, overview, watch state and history, with
/// one-tap links back to its season and show.
struct EpisodeDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(NotificationPreferences.self) private var prefs
    let ref: MediaRef
    let seasonNumber: Int
    let episodeNumber: Int

    @State private var season: SeasonDetail?
    @State private var error: Error?
    @State private var working = false
    @State private var showDatePicker = false
    @State private var confirmRemove: EpisodeWatch?

    private var episode: EpisodeInfo? { season?.episodes.first { $0.episodeNumber == episodeNumber } }
    private var showTitle: String { season?.tvTitle ?? ref.title ?? "Show" }

    private var showRef: MediaRef {
        MediaRef(source: ref.source, mediaType: .tv, mediaId: ref.mediaId,
                 title: season?.tvTitle ?? ref.title, image: season?.tvImage ?? ref.image)
    }

    private var neighbours: (previous: EpisodeInfo?, next: EpisodeInfo?) {
        guard let episodes = season?.episodes,
              let index = episodes.firstIndex(where: { $0.episodeNumber == episodeNumber }) else { return (nil, nil) }
        return (index > 0 ? episodes[index - 1] : nil,
                index + 1 < episodes.count ? episodes[index + 1] : nil)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hero
                if let episode {
                    VStack(alignment: .leading, spacing: 20) {
                        breadcrumbs
                        titleBlock(episode)
                        if !episode.hasAired { countdownCard(episode) }
                        watchCard(episode)
                        if let overview = episode.overview, !overview.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Overview").font(.title3.weight(.bold))
                                Text(overview).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        if !episode.history.isEmpty { historySection(episode) }
                        episodeSwitcher
                    }
                    .padding(.horizontal)
                    .transition(.opacity)
                } else if let error {
                    ErrorStateView(error: error) { Task { await load() } }
                } else if season != nil {
                    EmptyStateView(title: "Episode Not Found",
                                   message: "Season \(seasonNumber) doesn't list episode \(episodeNumber) yet.",
                                   symbol: "questionmark.square.dashed",
                                   actionTitle: "View Season \(seasonNumber)") { model.show(.season(showRef, seasonNumber)) }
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
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { model.show(.season(showRef, seasonNumber)) } label: {
                        Label("Season \(seasonNumber)", systemImage: "square.stack")
                    }
                    Button { model.show(.media(showRef)) } label: { Label(showTitle, systemImage: "tv") }
                    Divider()
                    Button {
                        prefs.toggleMute(showRef, title: showTitle)
                        NotificationScheduler.shared.scheduleRefreshSoon()
                    } label: {
                        Label(prefs.isMuted(showRef) ? "Unmute Show Alerts" : "Mute Show Alerts",
                              systemImage: prefs.isMuted(showRef) ? "bell" : "bell.slash")
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .task { await load() }
        .refreshable { await finishing { await load() } }
        .onChange(of: model.dataVersion) { Task { await load() } }
        .sheet(isPresented: $showDatePicker) {
            if let episode {
                WatchDateSheet(episode: episode) { date in Task { await watch(date: date) } }
                    .presentationDetents([.medium])
            }
        }
        .confirmationDialog("Remove this watch?", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let w = confirmRemove { Task { await deleteWatch(w) } } }
        }
    }

    // MARK: Pieces

    private var hero: some View {
        // Unaired episodes have no still yet: fall back to the season/show poster.
        let still = URL.poster(episode?.image)
        let poster = URL.poster(season?.image) ?? URL.poster(season?.tvImage) ?? URL.poster(ref.image)
        return ZStack(alignment: .bottomLeading) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let still {
                        RemoteImage(still, placeholderSymbol: "tv")
                    } else {
                        ZStack {
                            RemoteImage(poster, placeholderSymbol: "tv")
                                .blur(radius: 28, opaque: true)
                                .overlay(Color.black.opacity(0.2))
                            PosterView(url: poster, width: 96, cornerRadius: 10)
                                .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
                                .padding(.top, 40)
                        }
                    }
                }
                .clipped()
            LinearGradient(colors: [.clear, Color(uiColor: .systemGroupedBackground)],
                           startPoint: .init(x: 0.5, y: 0.45), endPoint: .bottom)
        }
        .frame(maxWidth: .infinity)
    }

    /// Tappable "Show › Season N" links back up the hierarchy.
    private var breadcrumbs: some View {
        HStack(spacing: 8) {
            Button { model.show(.media(showRef)) } label: {
                Label(showTitle, systemImage: "tv")
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
            Button { model.show(.season(showRef, seasonNumber)) } label: {
                Label("Season \(seasonNumber)", systemImage: "square.stack")
                    .fixedSize()
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
        .font(.subheadline.weight(.semibold))
        .controlSize(.small)
    }

    private func titleBlock(_ episode: EpisodeInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("S\(seasonNumber) · E\(episodeNumber)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.accentColor)
            Text(episode.title ?? "Episode \(episodeNumber)")
                .font(.title.weight(.bold))
            HStack(spacing: 10) {
                Label(airText(episode), systemImage: "calendar")
                if let rt = episode.runtime, !rt.isEmpty, rt != "Unknown runtime" {
                    Label(rt, systemImage: "clock")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    private func countdownCard(_ episode: EpisodeInfo) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "dot.radiowaves.left.and.right").font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                if let moment = episode.airMoment {
                    let timeUnknown = episode.airDatetime?.timeUnknown ?? true
                    Text(Formatters.countdown(to: moment, timeUnknown: timeUnknown).capitalizingFirst)
                        .font(.headline)
                    Text(prefs.isMuted(showRef) || !prefs.enabled ? "Alerts are off for this show"
                         : (timeUnknown ? "You'll get an alert on the day it airs" : "You'll get an alert the moment it airs"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Air date not announced").font(.headline)
                }
            }
            Spacer()
        }
        .cardStyle()
    }

    private func watchCard(_ episode: EpisodeInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if episode.isWatched {
                    Label(episode.history.count > 1 ? "Watched \(episode.history.count)×" : "Watched",
                          systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("Not watched", systemImage: "circle").foregroundStyle(.secondary)
                }
                Spacer()
                if let last = episode.history.first?.endDate {
                    Text(last.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .font(.subheadline.weight(.semibold))

            HStack(spacing: 10) {
                Button { Task { await watch() } } label: {
                    Label(episode.isWatched ? "Watch Again" : "Mark Watched",
                          systemImage: episode.isWatched ? "repeat" : "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                if episode.isWatched {
                    Button(role: .destructive) { Task { await unwatch() } } label: {
                        Label("Unwatch", systemImage: "eye.slash").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else if episodeNumber > 1 {
                    Button { Task { await watch(upTo: true) } } label: {
                        Label("Up to Here", systemImage: "checkmark.circle.badge.questionmark").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .disabled(working)

            Button { showDatePicker = true } label: {
                Label("Watched on a different date…", systemImage: "calendar.badge.clock").font(.subheadline)
            }
            .disabled(working)
        }
        .cardStyle()
        .overlay(alignment: .topTrailing) {
            if working { ProgressView().padding(14) }
        }
    }

    private func historySection(_ episode: EpisodeInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Watch History").font(.title3.weight(.bold))
            VStack(spacing: 0) {
                ForEach(Array(episode.history.enumerated()), id: \.element.id) { index, watch in
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(watch.endDate?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown date")
                        Spacer()
                        Button(role: .destructive) { confirmRemove = watch } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                    .font(.subheadline)
                    .padding(.vertical, 10)
                    if index < episode.history.count - 1 { Divider() }
                }
            }
            .padding(.horizontal, 14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var episodeSwitcher: some View {
        HStack(spacing: 10) {
            if let previous = neighbours.previous {
                Button { go(to: previous) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Previous", systemImage: "chevron.left").font(.caption.weight(.semibold))
                        Text("E\(previous.episodeNumber) · \(previous.title ?? "")").font(.footnote).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
            } else {
                Spacer().frame(maxWidth: .infinity)
            }
            if let next = neighbours.next {
                Button { go(to: next) } label: {
                    VStack(alignment: .trailing, spacing: 2) {
                        Label("Next", systemImage: "chevron.right").labelStyle(TrailingIconLabelStyle()).font(.caption.weight(.semibold))
                        Text("E\(next.episodeNumber) · \(next.title ?? "")").font(.footnote).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .buttonStyle(.bordered)
            } else {
                Spacer().frame(maxWidth: .infinity)
            }
        }
        .tint(.primary)
    }

    private func airText(_ episode: EpisodeInfo) -> String {
        if let e = episode.airDatetime, !e.dateUnknown {
            return e.timeUnknown ? e.datetime.formatted(date: .abbreviated, time: .omitted)
                                 : e.datetime.formatted(date: .abbreviated, time: .shortened)
        }
        if let d = episode.airMoment { return d.formatted(date: .abbreviated, time: .omitted) }
        return "Air date TBA"
    }

    // MARK: Actions

    private func go(to episode: EpisodeInfo) {
        Haptics.selection()
        model.replaceTop(with: .episode(showRef, season: seasonNumber, episode: episode.episodeNumber))
    }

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

    private func watch(date: Date? = nil, upTo: Bool = false) async {
        guard let api = model.api else { return }
        working = true
        defer { working = false }
        do {
            let r = try await api.watchEpisode(source: ref.source, mediaId: ref.mediaId, season: seasonNumber,
                                               episode: episodeNumber, date: date, upTo: upTo)
            Haptics.success()
            model.show(.success, upTo ? "Marked S\(seasonNumber) up to E\(episodeNumber) watched"
                                      : "Watched S\(seasonNumber) · E\(episodeNumber)")
            model.didMutate(messages: r.messages)
        } catch {
            Haptics.error()
            model.show(error: error)
        }
    }

    private func unwatch() async {
        guard let api = model.api else { return }
        working = true
        defer { working = false }
        do {
            let r = try await api.unwatchEpisode(source: ref.source, mediaId: ref.mediaId, season: seasonNumber, episode: episodeNumber)
            Haptics.tap()
            model.didMutate(messages: r.messages)
        } catch { model.show(error: error) }
    }

    private func deleteWatch(_ watch: EpisodeWatch) async {
        guard let api = model.api else { return }
        do {
            let r = try await api.deleteWatch(source: ref.source, mediaId: ref.mediaId, season: seasonNumber, episode: episodeNumber, watchId: watch.id)
            model.didMutate(messages: r.messages)
        } catch { model.show(error: error) }
    }
}

struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon }
    }
}

extension String {
    var capitalizingFirst: String { prefix(1).uppercased() + dropFirst() }
}
