import SwiftUI

struct MediaDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(NotificationPreferences.self) private var prefs
    @Environment(\.openURL) private var openURL
    let ref: MediaRef

    @State private var detail: MediaDetail?
    @State private var error: Error?
    @State private var editor: EditorContext?
    @State private var showLists = false
    @State private var synopsisExpanded = false
    @State private var working = false
    @State private var confirmDelete: MediaEntry?

    struct EditorContext: Identifiable {
        let id = UUID()
        var entry: MediaEntry?
        var newEntry: Bool
        var initialStatus: TrackStatus?
    }

    private var current: MediaEntry? { detail?.entries.first }
    private var type: MediaType { detail?.mediaType ?? ref.mediaType }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                DetailHero(title: detail?.title ?? ref.title ?? "",
                           image: detail?.image ?? ref.image,
                           type: type,
                           subtitle: heroSubtitle,
                           genres: detail?.genres ?? [],
                           score: detail?.score,
                           scoreCount: detail?.scoreCount)

                if let detail {
                    Group {
                        trackingSection(detail)
                        if type == .tv { seasonsSection(detail) }
                        upcomingSection(detail)
                        synopsisSection(detail)
                        InfoGrid(details: detail.details ?? [:], skip: ["format", "seasons", "episodes"])
                        providersSection(detail)
                        castSection(detail)
                        relatedSections(detail)
                        linksSection(detail)
                    }
                    .padding(.horizontal)
                    .transition(.opacity)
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
        .toolbar { toolbar }
        .task { await load() }
        .refreshable { await finishing { await load() } }
        .onChange(of: model.dataVersion) { Task { await load() } }
        .sheet(item: $editor) { ctx in
            TrackEditorSheet(type: type, source: ref.source, mediaId: ref.mediaId, seasonNumber: nil,
                             title: detail?.title ?? ref.title ?? "", maxProgress: detail?.maxProgress,
                             entry: ctx.entry, newEntry: ctx.newEntry, initialStatus: ctx.initialStatus)
        }
        .sheet(isPresented: $showLists) {
            ListsPickerSheet(ref: MediaRef(source: ref.source, mediaType: type, mediaId: ref.mediaId, title: detail?.title))
        }
        .confirmationDialog("Delete this entry?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let e = confirmDelete { Task { await delete(e) } }
            }
        } message: {
            Text("This removes your tracking data and history for this entry from Yamtrack.")
        }
    }

    private var heroSubtitle: String {
        guard let detail else { return type.label }
        var parts: [String] = []
        if let format = detail.details?["format"]?.displayString { parts.append(format) } else { parts.append(type.label) }
        let dateKeys = ["releaseDate", "release_date", "firstAirDate", "first_air_date", "startDate", "start_date"]
        if let date = dateKeys.compactMap({ detail.details?[$0]?.displayString }).first {
            parts.append(String(date.prefix(4)))
        }
        if let eps = detail.details?["episodes"]?.intValue, type != .movie { parts.append("\(eps) eps") }
        if let runtime = detail.details?["runtime"]?.displayString { parts.append(runtime) }
        return parts.joined(separator: " · ")
    }

    // MARK: Tracking

    @ViewBuilder
    private func trackingSection(_ detail: MediaDetail) -> some View {
        if let entry = current {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    StatusBadge(status: entry.status, type: type)
                    if let repeats = detail.entries.count > 1 ? detail.entries.count : nil {
                        Text("\(repeats) entries").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Edit") { editor = EditorContext(entry: entry, newEntry: false) }
                        .font(.subheadline.weight(.semibold))
                }

                HStack(spacing: 0) {
                    stat(title: "Your Score", value: entry.score.map { $0.formatted() } ?? "–", symbol: "star.fill", tint: .yellow)
                    Divider().frame(height: 36)
                    if type == .tv {
                        stat(title: "Watched", value: "\(entry.progress) eps", symbol: "play.fill", tint: .blue)
                        Divider().frame(height: 36)
                        stat(title: "Last", value: (entry.lastWatched?.isEmpty ?? true) ? "–" : entry.lastWatched!, symbol: "clock", tint: .orange)
                    } else if type == .movie {
                        stat(title: "Watched", value: entry.endDate?.formatted(.dateTime.month().day().year()) ?? "–", symbol: "calendar", tint: .orange)
                    } else {
                        stat(title: "Progress", value: entry.progressText, symbol: "play.fill", tint: .blue)
                    }
                }

                if type.hasProgressField {
                    HStack(spacing: 10) {
                        if let f = entry.fraction { ProgressBar(fraction: f, tint: type.tint, height: 6) }
                        else { Spacer() }
                        Button { Task { await progress(entry, increase: false) } } label: {
                            Image(systemName: "minus").frame(width: 32, height: 32)
                        }
                        .buttonStyle(.bordered)
                        .disabled(entry.progress == 0 || working)
                        Button { Task { await progress(entry, increase: true) } } label: {
                            Label("Episode \(entry.progress + 1)", systemImage: "checkmark")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(type.tint)
                        .disabled(working || (entry.maxProgress.map { $0 > 0 && entry.progress >= $0 } ?? false))
                    }
                }

                if type == .movie {
                    HStack {
                        if entry.status != .completed {
                            Button { Task { await quickStatus(.completed, entry: entry) } } label: {
                                Label("Mark Watched", systemImage: "checkmark.circle.fill").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                        } else {
                            Button { editor = EditorContext(entry: nil, newEntry: true, initialStatus: .completed) } label: {
                                Label("Log a Rewatch", systemImage: "repeat").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }

                if let notes = entry.notes, !notes.isEmpty {
                    Text(notes).font(.callout).foregroundStyle(.secondary)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                }

                if detail.entries.count > 1 {
                    DisclosureGroup("All Entries") {
                        ForEach(detail.entries) { e in
                            Button { editor = EditorContext(entry: e, newEntry: false) } label: {
                                HStack {
                                    StatusBadge(status: e.status, type: type, compact: true)
                                    if let s = e.score { ScoreBadge(score: s) }
                                    Spacer()
                                    Text((e.endDate ?? e.createdAt)?.formatted(date: .abbreviated, time: .omitted) ?? "")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 4)
                        }
                    }
                    .font(.subheadline)
                }
            }
            .cardStyle()
        } else {
            VStack(spacing: 12) {
                Text("Not in your library yet").font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach(addOptions, id: \.self) { status in
                        Button { Task { await add(status) } } label: {
                            VStack(spacing: 4) {
                                Image(systemName: status.symbol).font(.title3)
                                Text(status.label(for: type)).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(.bordered)
                        .tint(status.color)
                        .disabled(working)
                    }
                }
                Button("More options…") { editor = EditorContext(entry: nil, newEntry: false) }
                    .font(.footnote)
            }
            .cardStyle()
        }
    }

    private var addOptions: [TrackStatus] {
        type == .movie ? [.planning, .completed] : [.planning, .inProgress, .completed]
    }

    private func stat(title: String, value: String, symbol: String, tint: Color) -> some View {
        VStack(spacing: 4) {
            Label(title, systemImage: symbol).font(.caption2).foregroundStyle(.secondary).labelStyle(.titleOnly)
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Seasons

    @ViewBuilder
    private func seasonsSection(_ detail: MediaDetail) -> some View {
        let seasons = detail.related?["seasons"] ?? []
        if !seasons.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Seasons", subtitle: "\(seasons.filter { ($0.seasonNumber ?? 0) > 0 }.count) seasons")
                VStack(spacing: 8) {
                    ForEach(seasons) { season in
                        Button {
                            model.open(.season(MediaRef(source: ref.source, mediaType: .tv, mediaId: ref.mediaId,
                                                        title: detail.title, image: detail.image), season.seasonNumber ?? 0))
                        } label: {
                            SeasonRow(season: season, userSeason: current?.seasons?.first { $0.seasonNumber == season.seasonNumber })
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: Upcoming

    @ViewBuilder
    private func upcomingSection(_ detail: MediaDetail) -> some View {
        let upcoming = (detail.upcoming ?? []).filter { !$0.dateUnknown && ($0.datetime > .now.addingTimeInterval(-6 * 3600) || $0.timeUnknown) }
        if !upcoming.isEmpty && type != .movie {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionHeader(title: "Upcoming", symbol: "calendar.badge.clock", tint: .orange)
                    Button {
                        Haptics.selection()
                        prefs.toggleMute(ref, title: detail.title)
                        NotificationScheduler.shared.scheduleRefreshSoon()
                    } label: {
                        Image(systemName: prefs.isMuted(ref) ? "bell.slash.fill" : "bell.fill")
                            .foregroundStyle(prefs.isMuted(ref) ? Color.secondary : Color.orange)
                    }
                    .accessibilityLabel(prefs.isMuted(ref) ? "Unmute alerts" : "Mute alerts")
                }
                VStack(spacing: 0) {
                    ForEach(Array(upcoming.prefix(4).enumerated()), id: \.element.id) { index, event in
                        Button {
                            if let route = Route.forEvent(event), type == .tv { model.open(route) }
                        } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(event.episodeLabel ?? event.title).font(.subheadline.weight(.semibold))
                                Text(Formatters.airTime(event)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Formatters.countdown(to: event.datetime, timeUnknown: event.timeUnknown))
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Color.orange.opacity(0.15), in: Capsule())
                                .foregroundStyle(.orange)
                            if type == .tv {
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(type != .tv)
                        if index < min(upcoming.count, 4) - 1 { Divider() }
                    }
                }
                .padding(.horizontal, 14)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                if prefs.isMuted(ref) {
                    Text("Alerts muted for this title.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Synopsis / Info

    @ViewBuilder
    private func synopsisSection(_ detail: MediaDetail) -> some View {
        if let synopsis = detail.synopsis, !synopsis.isEmpty, !synopsis.lowercased().hasPrefix("no synopsis") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Overview").font(.title3.weight(.bold))
                Text(synopsis)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(synopsisExpanded ? nil : 5)
                    .animation(.easeInOut, value: synopsisExpanded)
                Button(synopsisExpanded ? "Show Less" : "Read More") { synopsisExpanded.toggle() }
                    .font(.subheadline.weight(.medium))
            }
        }
    }

    @ViewBuilder
    private func providersSection(_ detail: MediaDetail) -> some View {
        if let providers = detail.watchProviders, !providers.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Where to Watch").font(.title3.weight(.bold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(providers) { p in
                            VStack(spacing: 4) {
                                RemoteImage(URL.poster(p.image))
                                    .frame(width: 48, height: 48)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                Text(p.providerName ?? "").font(.caption2).lineLimit(1).frame(width: 64)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func castSection(_ detail: MediaDetail) -> some View {
        if let cast = detail.cast, !cast.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Cast").font(.title3.weight(.bold))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(cast, id: \.stableId) { member in
                            VStack(spacing: 6) {
                                RemoteImage(URL.poster(member.image), placeholderSymbol: "person.fill")
                                    .frame(width: 72, height: 72)
                                    .clipShape(Circle())
                                Text(member.name ?? "").font(.caption.weight(.semibold)).lineLimit(1)
                                Text(member.character ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(width: 84)
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
    }

    @ViewBuilder
    private func relatedSections(_ detail: MediaDetail) -> some View {
        let sections = (detail.related ?? [:]).filter { $0.key != "seasons" && !$0.value.isEmpty }
            .sorted { order($0.key) < order($1.key) }
        ForEach(sections, id: \.key) { key, cards in
            VStack(alignment: .leading, spacing: 10) {
                Text(Formatters.humanize(key)).font(.title3.weight(.bold))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(cards) { card in
                            Button { model.open(.media(card.ref)) } label: {
                                MediaCardCell(card: card).frame(width: 110)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { QuickTrackMenu(card: card) }
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
    }

    private func order(_ key: String) -> Int {
        let k = key.lowercased()
        if k.contains("collection") { return 0 }
        if k.contains("related") { return 1 }
        if k.contains("recommend") { return 3 }
        return 2
    }

    @ViewBuilder
    private func linksSection(_ detail: MediaDetail) -> some View {
        let links = (detail.externalLinks ?? [:]).sorted { $0.key < $1.key }
        if !links.isEmpty || detail.sourceUrl != nil {
            VStack(alignment: .leading, spacing: 10) {
                Text("Links").font(.title3.weight(.bold))
                FlowLayout(spacing: 8) {
                    if let s = detail.sourceUrl, let url = URL(string: s) {
                        linkButton(sourceName(detail.source), url: url)
                    }
                    ForEach(links, id: \.key) { name, value in
                        if let url = URL(string: value) { linkButton(name, url: url) }
                    }
                }
            }
        }
    }

    private func sourceName(_ source: String) -> String {
        switch source {
        case "tmdb": "TMDB"
        case "mal": "MyAnimeList"
        case "anilist": "AniList"
        default: source.capitalized
        }
    }

    private func linkButton(_ title: String, url: URL) -> some View {
        Button { openURL(url) } label: {
            Label(title, systemImage: "arrow.up.right.square")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.thinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { showLists = true } label: { Image(systemName: "text.badge.plus") }
                .accessibilityLabel("Add to list")
            Menu {
                if let entry = current {
                    Button { editor = EditorContext(entry: entry, newEntry: false) } label: { Label("Edit Tracking", systemImage: "pencil") }
                    if type != .tv {
                        Button { editor = EditorContext(entry: nil, newEntry: true) } label: { Label("Add New Entry (Rewatch)", systemImage: "repeat") }
                    }
                    Button { model.open(.history(MediaRef(source: ref.source, mediaType: type, mediaId: ref.mediaId, title: detail?.title), type)) } label: {
                        Label("History", systemImage: "clock.arrow.circlepath")
                    }
                } else {
                    Button { editor = EditorContext(entry: nil, newEntry: false) } label: { Label("Track…", systemImage: "plus") }
                }
                Button { showLists = true } label: { Label("Lists", systemImage: "list.bullet") }
                if type != .movie {
                    Button { prefs.toggleMute(ref, title: detail?.title); NotificationScheduler.shared.scheduleRefreshSoon() } label: {
                        Label(prefs.isMuted(ref) ? "Unmute Alerts" : "Mute Alerts", systemImage: prefs.isMuted(ref) ? "bell" : "bell.slash")
                    }
                }
                Button { Task { await sync() } } label: { Label("Refresh Metadata", systemImage: "arrow.triangle.2.circlepath") }
                if let s = detail?.sourceUrl, let url = URL(string: s) {
                    ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                }
                if let entry = current {
                    Divider()
                    Button(role: .destructive) { confirmDelete = entry } label: { Label("Remove from Library", systemImage: "trash") }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    // MARK: Actions

    private func load() async {
        guard let api = model.api else { return }
        do {
            let d = try await api.detail(ref)
            withAnimation(.easeOut(duration: 0.25)) { detail = d }
            error = nil
        } catch is CancellationError {
        } catch {
            if detail == nil { self.error = error } else { model.show(error: error) }
        }
    }

    private func add(_ status: TrackStatus) async {
        guard let api = model.api else { return }
        working = true
        defer { working = false }
        do {
            var changes = APIClient.TrackChanges()
            changes.status = status
            if status == .completed && type != .tv { changes.endDate = .some(Date()) }
            if status == .inProgress && type != .tv { changes.startDate = .some(Date()) }
            let r = try await api.save(type: type, source: ref.source, mediaId: ref.mediaId, changes: changes)
            Haptics.success()
            model.show(.success, "Added as \(status.label(for: type))")
            model.didMutate(messages: r.messages)
        } catch {
            Haptics.error()
            model.show(error: error)
        }
    }

    private func quickStatus(_ status: TrackStatus, entry: MediaEntry) async {
        guard let api = model.api else { return }
        working = true
        defer { working = false }
        do {
            var changes = APIClient.TrackChanges()
            changes.status = status
            if status == .completed && entry.endDate == nil { changes.endDate = .some(Date()) }
            let r = try await api.save(type: type, source: ref.source, mediaId: ref.mediaId, instanceId: entry.id, changes: changes)
            Haptics.success()
            model.didMutate(messages: r.messages)
        } catch {
            model.show(error: error)
        }
    }

    private func progress(_ entry: MediaEntry, increase: Bool) async {
        guard let api = model.api else { return }
        working = true
        defer { working = false }
        do {
            let r = try await api.changeProgress(entry: entry, increase: increase)
            increase ? Haptics.success() : Haptics.tap()
            model.didMutate(messages: r.messages)
        } catch {
            Haptics.error()
            model.show(error: error)
        }
    }

    private func delete(_ entry: MediaEntry) async {
        guard let api = model.api else { return }
        do {
            let r = try await api.deleteEntry(type: type, source: ref.source, mediaId: ref.mediaId, instanceId: entry.id)
            Haptics.warning()
            model.show(.info, "Removed from your library")
            model.didMutate(messages: r.messages)
        } catch {
            model.show(error: error)
        }
    }

    private func sync() async {
        guard let api = model.api else { return }
        do {
            _ = try await api.sync(MediaRef(source: ref.source, mediaType: type, mediaId: ref.mediaId))
            model.show(.success, "Metadata refreshed")
            await load()
        } catch {
            model.show(error: error)
        }
    }
}

// MARK: - Pieces

struct DetailHero: View {
    let title: String
    let image: String?
    let type: MediaType
    let subtitle: String
    let genres: [String]
    let score: Double?
    let scoreCount: Int?
    var topContent: String? = nil
    var onTopContentTap: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            hero
            if !genres.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) { ForEach(genres, id: \.self) { TagView(text: $0) } }
                        .padding(.horizontal)
                }
            }
        }
    }

    private var hero: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { geo in
                RemoteImage(URL.poster(image), placeholderSymbol: type.symbol)
                    .frame(width: geo.size.width, height: geo.size.height + max(0, geo.frame(in: .global).minY))
                    .blur(radius: 30, opaque: true)
                    .overlay(Color.black.opacity(0.25))
                    .offset(y: -max(0, geo.frame(in: .global).minY))
            }
            .frame(height: 360)
            .clipped()

            LinearGradient(colors: [.clear, Color(uiColor: .systemGroupedBackground)],
                           startPoint: .init(x: 0.5, y: 0.35), endPoint: .bottom)

            HStack(alignment: .bottom, spacing: 16) {
                PosterView(url: URL.poster(image), width: 120, cornerRadius: 12, symbol: type.symbol)
                    .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
                VStack(alignment: .leading, spacing: 6) {
                    if let topContent {
                        if let onTopContentTap {
                            Button(action: onTopContentTap) {
                                HStack(spacing: 3) {
                                    Text(topContent).lineLimit(1)
                                    Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Opens the show")
                        } else {
                            Text(topContent).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    Text(title)
                        .font(.title2.weight(.bold))
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    HStack(spacing: 8) {
                        TypeChip(type: type)
                        if let score, score > 0 {
                            ScoreBadge(score: score, label: scoreCount.map { "(\($0.formatted(.number.notation(.compactName))))" })
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal)
            .padding(.bottom, 4)
        }
        .frame(height: 360)
    }
}

struct InfoGrid: View {
    let details: [String: JSONValue]
    var skip: Set<String> = []

    private var rows: [(String, String)] {
        let preferred = ["status", "releaseDate", "firstAirDate", "lastAirDate", "startDate", "endDate", "season",
                         "broadcast", "runtime", "totalRuntime", "studios", "country", "languages", "source"]
        let normalized = details.map { (key: camel($0.key), value: $0.value) }
        let skipped = Set(skip.map(camel))
        return normalized
            .filter { !skipped.contains($0.key) }
            .compactMap { pair -> (String, String)? in
                guard let v = pair.value.displayString, !v.isEmpty else { return nil }
                return (pair.key, v)
            }
            .sorted { (preferred.firstIndex(of: $0.0) ?? 99, $0.0) < (preferred.firstIndex(of: $1.0) ?? 99, $1.0) }
    }

    private func camel(_ key: String) -> String {
        let parts = key.split(separator: "_")
        guard parts.count > 1 else { return key }
        return parts.enumerated().map { $0.offset == 0 ? String($0.element) : $0.element.capitalized }.joined()
    }

    var body: some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Details").font(.title3.weight(.bold))
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)],
                          alignment: .leading, spacing: 14) {
                    ForEach(rows, id: \.0) { key, value in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Formatters.humanize(key)).font(.caption).foregroundStyle(.secondary)
                            Text(value).font(.subheadline).lineLimit(3)
                        }
                    }
                }
                .cardStyle()
            }
        }
    }
}

struct SeasonRow: View {
    let season: MediaCard
    let userSeason: SeasonSummary?

    var body: some View {
        HStack(spacing: 12) {
            PosterView(url: URL.poster(season.image), width: 50, cornerRadius: 6, symbol: "tv")
            VStack(alignment: .leading, spacing: 4) {
                Text(season.seasonTitle ?? "Season \(season.seasonNumber ?? 0)").font(.subheadline.weight(.semibold))
                HStack(spacing: 6) {
                    if let eps = season.maxProgress { Text("\(eps) episodes") }
                    if let date = season.firstAirDate, !date.isEmpty { Text("· \(String(date.prefix(4)))") }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let user = userSeason {
                    HStack(spacing: 8) {
                        StatusBadge(status: user.status, type: .season, compact: true)
                        if let max = season.maxProgress, max > 0 {
                            ProgressBar(fraction: Double(user.progress) / Double(max), tint: user.status.color, height: 3)
                            Text("\(user.progress)/\(max)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .cardStyle(padding: 10)
    }
}
