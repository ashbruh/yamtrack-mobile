import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("home.sort") private var sortRaw = HomeSort.upcoming.rawValue
    @AppStorage("home.filter") private var filterRaw = "all"

    @State private var home: HomeResponse?
    @State private var upcoming: [EventInfo] = []
    @State private var error: Error?
    @State private var isLoading = false
    @State private var busyIds: Set<Int> = []

    private var sort: HomeSort { HomeSort(rawValue: sortRaw) ?? .upcoming }
    private var filter: MediaType? { MediaType(rawValue: filterRaw) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if !upcomingFiltered.isEmpty {
                    airingSoon
                }
                if let home {
                    continueWatching(home)
                    planning(home)
                    if inProgress(home).isEmpty && planned(home).isEmpty && upcomingFiltered.isEmpty {
                        EmptyStateView(title: "Nothing Up Next",
                                       message: "Start tracking a show, movie or anime and it will appear here.",
                                       symbol: "sparkles.tv",
                                       actionTitle: "Find Something to Watch") { model.selectedTab = .search }
                            .padding(.top, 60)
                    }
                } else if let error {
                    ErrorStateView(error: error) { Task { await load() } }
                        .padding(.top, 80)
                } else {
                    LoadingView().padding(.top, 120)
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Up Next")
        .toolbar { toolbar }
        .refreshable { await finishing { await load() } }
        .task { await finishing { await load() } }
        .onChange(of: model.dataVersion) { Task { await load(silent: true) } }
        .onChange(of: sortRaw) { Task { await load() } }
    }

    // MARK: Sections

    private var upcomingFiltered: [EventInfo] {
        upcoming.filter { e in
            guard !e.dateUnknown else { return false }
            if let filter { return e.parentType == filter }
            return true
        }
    }

    private var airingSoon: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Airing Soon", subtitle: "Next 7 days", symbol: "dot.radiowaves.left.and.right", tint: .red) {
                model.selectedTab = .calendar
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(upcomingFiltered.prefix(15)) { event in
                        Button {
                            if let route = Route.forEvent(event) { model.open(route) }
                        } label: {
                            AiringCard(event: event)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollClipDisabled()
        }
    }

    private func inProgress(_ home: HomeResponse) -> [MediaEntry] {
        entries(home, status: .inProgress)
    }

    private func planned(_ home: HomeResponse) -> [MediaEntry] {
        entries(home, status: .planning)
    }

    private func entries(_ home: HomeResponse, status: TrackStatus) -> [MediaEntry] {
        let groups = home.sections.first { $0.status == status }?.groups ?? []
        return groups
            .filter { g in
                guard let filter else { return true }
                return g.mediaType == filter || (filter == .tv && g.mediaType == .season)
            }
            .flatMap(\.items)
    }

    @ViewBuilder
    private func continueWatching(_ home: HomeResponse) -> some View {
        let items = inProgress(home)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Continue Watching", subtitle: "\(items.count) in progress", symbol: "play.circle.fill", tint: .blue)
                VStack(spacing: 10) {
                    ForEach(items) { entry in
                        ContinueCard(entry: entry, isBusy: busyIds.contains(entry.id)) {
                            Task { await advance(entry) }
                        }
                        .onTapGesture { open(entry.item) }
                        .contextMenu { contextMenu(for: entry) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func planning(_ home: HomeResponse) -> some View {
        let items = planned(home)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Planning", subtitle: "\(items.count) saved for later", symbol: "bookmark.fill", tint: .purple)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(items) { entry in
                            Button { open(entry.item) } label: {
                                MediaEntryCell(entry: entry).frame(width: 110)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { contextMenu(for: entry) }
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for entry: MediaEntry) -> some View {
        Button { open(entry.item) } label: { Label("Open", systemImage: "arrow.up.forward.app") }
        if entry.mediaType != .movie {
            Button { Task { await advance(entry) } } label: { Label("Watched Next Episode", systemImage: "checkmark.circle") }
            Button { Task { await advance(entry, increase: false) } } label: { Label("Undo Last Episode", systemImage: "arrow.uturn.backward") }
        }
        if entry.mediaType == .season {
            Button { model.open(.media(MediaRef(source: entry.item.source, mediaType: .tv, mediaId: entry.item.mediaId, title: entry.item.title, image: entry.item.image))) }
                label: { Label("Show Details", systemImage: "tv") }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Show", selection: $filterRaw) {
                    Text("Everything").tag("all")
                    ForEach(model.browsableTypes) { type in
                        Label(type.pluralLabel, systemImage: type.symbol).tag(type.rawValue)
                    }
                }
                Picker("Sort", selection: $sortRaw) {
                    ForEach(HomeSort.allCases) { Text($0.label).tag($0.rawValue) }
                }
            } label: {
                Image(systemName: "line.3.horizontal.decrease.circle")
            }
        }
    }

    // MARK: Actions

    private func open(_ item: ItemRef) {
        if item.mediaType == .season, let s = item.seasonNumber {
            model.open(.season(MediaRef(source: item.source, mediaType: .tv, mediaId: item.mediaId, title: item.title, image: item.image), s))
        } else {
            model.open(.media(item.ref))
        }
    }

    private func load(silent: Bool = false) async {
        guard let api = model.api else { return }
        if !silent { isLoading = true }
        defer { isLoading = false }
        async let calendarTask: Void = loadUpcoming(api)
        do {
            for try await response in api.home(sort: sort) {
                withAnimation(.snappy) { home = response }
                error = nil
            }
            model.showServerMessages(home?.messages)
        } catch is CancellationError {
        } catch {
            if home == nil { self.error = error } else if !silent { model.show(error: error) }
        }
        await calendarTask
    }

    private func loadUpcoming(_ api: APIClient) async {
        let now = Date()
        guard let end = Calendar.current.date(byAdding: .day, value: 7, to: now),
              let start = Calendar.current.date(byAdding: .day, value: -1, to: now),
              let response = try? await api.calendar(from: start, to: end) else { return }
        let cutoff = now.addingTimeInterval(-3 * 3600)
        withAnimation(.snappy) {
            upcoming = response.events
                .filter { $0.timeUnknown ? Calendar.current.startOfDay(for: $0.datetime) >= Calendar.current.startOfDay(for: now) : $0.datetime >= cutoff }
                .sorted { $0.datetime < $1.datetime }
        }
    }

    private func advance(_ entry: MediaEntry, increase: Bool = true) async {
        guard let api = model.api, !busyIds.contains(entry.id) else { return }
        busyIds.insert(entry.id)
        defer { busyIds.remove(entry.id) }
        do {
            let response = try await api.changeProgress(entry: entry, increase: increase)
            increase ? Haptics.success() : Haptics.tap()
            if let updated = response.entry {
                replace(updated)
                let label = entry.mediaType == .season
                    ? "S\(updated.item.seasonNumber ?? 0) · E\(updated.progress)"
                    : "Episode \(updated.progress)"
                model.show(.success, increase ? "Watched \(label) of \(updated.item.title)" : "Undid last episode of \(updated.item.title)")
            }
            model.didMutate(messages: response.messages)
        } catch {
            Haptics.error()
            model.show(error: error)
        }
    }

    private func replace(_ updated: MediaEntry) {
        guard var current = home else { return }
        current = HomeResponse(
            sort: current.sort,
            sections: current.sections.map { section in
                HomeSection(status: section.status, groups: section.groups.map { group in
                    HomeGroup(mediaType: group.mediaType, total: group.total, items: group.items.map { item in
                        guard item.id == updated.id, item.mediaType == updated.mediaType else { return item }
                        // Keep max progress / next event from the home payload when missing.
                        return MediaEntry(id: updated.id, mediaType: updated.mediaType, item: updated.item,
                                          status: updated.status, score: updated.score, progress: updated.progress,
                                          maxProgress: updated.maxProgress ?? item.maxProgress,
                                          progressedAt: updated.progressedAt, startDate: updated.startDate,
                                          endDate: updated.endDate, notes: updated.notes, createdAt: updated.createdAt,
                                          repeats: item.repeats, nextEvent: updated.nextEvent ?? item.nextEvent,
                                          lastWatched: updated.lastWatched, seasons: updated.seasons, episodes: nil)
                    })
                })
            },
            messages: nil
        )
        withAnimation(.snappy) { home = current }
    }
}

// MARK: - Cards

struct ContinueCard: View {
    let entry: MediaEntry
    var isBusy: Bool
    var onAdvance: () -> Void

    private var subtitle: String {
        switch entry.mediaType {
        case .season:
            let next = entry.progress + 1
            if let max = entry.maxProgress, max > 0, entry.progress >= max {
                return "Season \(entry.item.seasonNumber ?? 0) · All caught up"
            }
            return "Season \(entry.item.seasonNumber ?? 0) · Next: Episode \(next)"
        case .anime:
            if let max = entry.maxProgress, max > 0, entry.progress >= max { return "All caught up" }
            return "Next: Episode \(entry.progress + 1)"
        case .movie:
            return "Movie"
        default:
            return entry.progressText
        }
    }

    private var caughtUp: Bool {
        guard let max = entry.maxProgress, max > 0 else { return false }
        return entry.progress >= max
    }

    var body: some View {
        HStack(spacing: 14) {
            PosterView(url: entry.item.imageURL, width: 64, cornerRadius: 8, symbol: entry.mediaType.symbol)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(entry.item.title)
                        .font(.headline)
                        .lineLimit(1)
                    if let behind = entry.behind, behind > 0 {
                        Text("\(behind) new")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(.white)
                            .background(Color.red.gradient, in: Capsule())
                    }
                }
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let next = entry.nextEvent, !next.dateUnknown {
                    Label("\(next.episodeLabel ?? "Next") \(Formatters.countdown(to: next.datetime, timeUnknown: next.timeUnknown))",
                          systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let fraction = entry.fraction {
                    HStack(spacing: 8) {
                        ProgressBar(fraction: fraction, tint: entry.mediaType.tint)
                        Text(entry.progressText).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if entry.mediaType != .movie {
                Button(action: onAdvance) {
                    ZStack {
                        Circle().fill(caughtUp ? Color.secondary.opacity(0.15) : entry.mediaType.tint.opacity(0.18))
                        if isBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: caughtUp ? "checkmark" : "plus")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(caughtUp ? Color.secondary : entry.mediaType.tint)
                        }
                    }
                    .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel("Mark next episode watched")
            }
        }
        .cardStyle(padding: 12)
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

struct AiringCard: View {
    let event: EventInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                RemoteImage(event.item?.imageURL, placeholderSymbol: event.parentType.symbol)
                    .frame(width: 150, height: 210)
                    .clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Formatters.countdown(to: event.datetime, timeUnknown: event.timeUnknown))
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(isSoon ? Color.red : Color.black.opacity(0.5), in: Capsule())
                    if let ep = event.episodeLabel {
                        Text(ep).font(.subheadline.weight(.semibold))
                    }
                }
                .foregroundStyle(.white)
                .padding(10)
            }
            .frame(width: 150, height: 210)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(event.item?.title ?? event.title).font(.footnote.weight(.semibold)).lineLimit(1)
                Text(Formatters.airTime(event)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 150, alignment: .leading)
        }
    }

    private var isSoon: Bool {
        let interval = event.datetime.timeIntervalSinceNow
        return !event.timeUnknown && interval < 6 * 3600
    }
}
