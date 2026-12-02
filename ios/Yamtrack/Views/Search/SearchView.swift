import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("search.type") private var typeRaw = MediaType.tv.rawValue
    @AppStorage("search.recent") private var recentRaw = ""

    @State private var query = ""
    @State private var results: [MediaCard] = []
    @State private var page = 1
    @State private var totalPages = 1
    @State private var isSearching = false
    @State private var error: Error?
    @State private var sources: [String: SourceInfo] = [:]
    @State private var sourceByType: [String: String] = [:]
    @State private var searchTask: Task<Void, Never>?
    @State private var lastQueryKey = ""

    private var type: MediaType { MediaType(rawValue: typeRaw) ?? .tv }
    private var searchableTypes: [MediaType] { model.browsableTypes.filter(\.isSearchable) }
    private var recent: [String] { recentRaw.split(separator: "\n").map(String.init) }

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 14, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                typePicker
                if let info = sources[type.rawValue], info.sources.count > 1 {
                    sourcePicker(info)
                }
                content
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Search")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(type.pluralLabel.lowercased())")
        .onSubmit(of: .search) { runSearch(immediate: true) }
        .onChange(of: query) { runSearch() }
        .onChange(of: typeRaw) { results = []; runSearch(immediate: true) }
        .task {
            consumePendingSearch()
            if sources.isEmpty, let api = model.api, let s = try? await api.sources() { sources = s }
        }
        .onChange(of: model.pendingSearch?.query) { consumePendingSearch() }
        .onChange(of: model.dataVersion) {
            // Refresh tracked badges after edits.
            if !query.isEmpty { lastQueryKey = ""; runSearch(immediate: true) }
        }
    }

    private var typePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(searchableTypes) { t in
                    Button {
                        Haptics.selection()
                        typeRaw = t.rawValue
                    } label: {
                        Label(t.pluralLabel, systemImage: t.symbol)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .foregroundStyle(t == type ? .white : .primary)
                            .background(t == type ? AnyShapeStyle(t.tint.gradient) : AnyShapeStyle(.thinMaterial), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func sourcePicker(_ info: SourceInfo) -> some View {
        Picker("Source", selection: Binding(
            get: { sourceByType[type.rawValue] ?? info.default },
            set: { sourceByType[type.rawValue] = $0; results = []; lastQueryKey = ""; runSearch(immediate: true) }
        )) {
            ForEach(info.sources, id: \.value) { Text($0.label).tag($0.value) }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    private var content: some View {
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            recentSearches
        } else if let error, results.isEmpty {
            ErrorStateView(error: error) { lastQueryKey = ""; runSearch(immediate: true) }.padding(.top, 40)
        } else if results.isEmpty && isSearching {
            LoadingView(label: "Searching…").padding(.top, 60)
        } else if results.isEmpty && !lastQueryKey.isEmpty {
            EmptyStateView(title: "No Results", message: "Nothing matched “\(query)”. Try another title or source.", symbol: "magnifyingglass")
                .padding(.top, 40)
        } else {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(results) { card in
                    Button { model.open(.media(card.ref)) } label: { MediaCardCell(card: card) }
                        .buttonStyle(.plain)
                        .contextMenu { QuickTrackMenu(card: card) }
                        .onAppear {
                            if card.id == results.last?.id { loadMore() }
                        }
                }
            }
            if isSearching && !results.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding()
            }
        }
    }

    @ViewBuilder
    private var recentSearches: some View {
        if recent.isEmpty {
            EmptyStateView(title: "Find Something to Track",
                           message: "Search The Movie Database, MyAnimeList or AniList and add titles to your Yamtrack library.",
                           symbol: "sparkle.magnifyingglass")
                .padding(.top, 40)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Recent Searches").font(.headline)
                    Spacer()
                    Button("Clear") { recentRaw = "" }.font(.subheadline)
                }
                FlowLayout(spacing: 8) {
                    ForEach(recent, id: \.self) { term in
                        Button { query = term; runSearch(immediate: true) } label: {
                            Label(term, systemImage: "clock.arrow.circlepath")
                                .font(.subheadline)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(.thinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.top, 8)
        }
    }

    // MARK: Search

    private func consumePendingSearch() {
        guard let pending = model.pendingSearch else { return }
        model.pendingSearch = nil
        if let t = pending.type, t.isSearchable { typeRaw = t.rawValue }
        query = pending.query
        lastQueryKey = ""
        runSearch(immediate: true)
    }

    private var currentSource: String? { sourceByType[type.rawValue] }

    private func runSearch(immediate: Bool = false) {
        let term = query.trimmingCharacters(in: .whitespaces)
        searchTask?.cancel()
        guard !term.isEmpty else {
            results = []; lastQueryKey = ""; error = nil
            return
        }
        let key = "\(type.rawValue)|\(currentSource ?? "")|\(term)"
        guard key != lastQueryKey else { return }
        searchTask = Task {
            if !immediate { try? await Task.sleep(for: .milliseconds(450)) }
            guard !Task.isCancelled else { return }
            await perform(term: term, key: key, page: 1)
        }
    }

    private func loadMore() {
        guard !isSearching, page < totalPages else { return }
        let term = query.trimmingCharacters(in: .whitespaces)
        Task { await perform(term: term, key: lastQueryKey, page: page + 1) }
    }

    private func perform(term: String, key: String, page: Int) async {
        guard let api = model.api else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let response = try await api.search(type: type, query: term, source: currentSource, page: page)
            guard !Task.isCancelled else { return }
            withAnimation(.snappy) {
                results = page == 1 ? response.results : results + response.results.filter { r in !results.contains { $0.id == r.id } }
            }
            self.page = response.page
            totalPages = response.totalPages
            lastQueryKey = key
            error = nil
            if page == 1 { remember(term) }
        } catch is CancellationError {
        } catch {
            self.error = error
            lastQueryKey = key
        }
    }

    private func remember(_ term: String) {
        var list = recent.filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        list.insert(term, at: 0)
        recentRaw = list.prefix(10).joined(separator: "\n")
    }
}

/// Long-press menu for quickly adding a search result.
struct QuickTrackMenu: View {
    @Environment(AppModel.self) private var model
    let card: MediaCard

    var body: some View {
        if card.tracked == nil {
            Button { track(.planning) } label: { Label("Add to Planning", systemImage: TrackStatus.planning.symbol) }
            Button { track(.inProgress) } label: { Label("Start Watching", systemImage: TrackStatus.inProgress.symbol) }
            Button { track(.completed) } label: { Label("Mark Completed", systemImage: TrackStatus.completed.symbol) }
        } else {
            Label("In your library", systemImage: "checkmark")
        }
    }

    private func track(_ status: TrackStatus) {
        guard let api = model.api else { return }
        Task {
            do {
                var changes = APIClient.TrackChanges()
                changes.status = status
                let r = try await api.save(type: card.mediaType, source: card.source, mediaId: card.mediaId, changes: changes)
                Haptics.success()
                model.show(.success, "Added \(card.title ?? "title") as \(status.label(for: card.mediaType))")
                model.didMutate(messages: r.messages)
            } catch {
                model.show(error: error)
            }
        }
    }
}
