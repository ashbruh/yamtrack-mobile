import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("library.type") private var typeRaw = MediaType.tv.rawValue

    private var type: MediaType {
        let t = MediaType(rawValue: typeRaw) ?? .tv
        return model.browsableTypes.contains(t) ? t : (model.browsableTypes.first ?? .tv)
    }

    var body: some View {
        LibraryListView(type: type, showsTypePicker: true, typeRaw: $typeRaw)
            .id(type)
    }
}

struct LibraryListView: View {
    @Environment(AppModel.self) private var model
    let type: MediaType
    var showsTypePicker = false
    var typeRaw: Binding<String>? = nil

    @AppStorage("library.grid") private var useGrid = true
    @State private var status: StatusFilter = .all
    @State private var sort: LibrarySort = .title
    @State private var search = ""
    @State private var entries: [MediaEntry] = []
    @State private var page = 1
    @State private var hasNext = false
    @State private var total = 0
    @State private var counts: [String: Int] = [:]
    @State private var isLoading = false
    @State private var loaded = false
    @State private var error: Error?
    @State private var searchTask: Task<Void, Never>?

    init(type: MediaType, showsTypePicker: Bool = false, typeRaw: Binding<String>? = nil) {
        self.type = type
        self.showsTypePicker = showsTypePicker
        self.typeRaw = typeRaw
        let defaults = UserDefaults.standard
        _status = State(initialValue: StatusFilter(rawValue: defaults.string(forKey: "library.status.\(type.rawValue)") ?? "") ?? .all)
        _sort = State(initialValue: LibrarySort(rawValue: defaults.string(forKey: "library.sort.\(type.rawValue)") ?? "") ?? .title)
    }

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 14, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if showsTypePicker { typePicker }
                statusChips
                if !loaded && error == nil {
                    LoadingView().padding(.top, 80)
                } else if let error, entries.isEmpty {
                    ErrorStateView(error: error) { Task { await reload() } }.padding(.top, 40)
                } else if entries.isEmpty {
                    EmptyStateView(title: search.isEmpty ? "Nothing Here Yet" : "No Matches",
                                   message: search.isEmpty ? "\(type.pluralLabel) you track with this status will appear here." : "No \(type.pluralLabel.lowercased()) match “\(search)”.",
                                   symbol: type.symbol)
                        .padding(.top, 40)
                } else if useGrid {
                    grid
                } else {
                    rows
                }
                if isLoading && !entries.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding()
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(showsTypePicker ? "Library" : type.pluralLabel)
        .searchable(text: $search, prompt: "Filter \(type.pluralLabel.lowercased())")
        .toolbar { toolbar }
        .refreshable { await finishing { await reload() } }
        .task { if !loaded { await finishing { await reload() } } }
        .onChange(of: status) {
            UserDefaults.standard.set(status.rawValue, forKey: "library.status.\(type.rawValue)")
            Task { await reload() }
        }
        .onChange(of: sort) {
            UserDefaults.standard.set(sort.rawValue, forKey: "library.sort.\(type.rawValue)")
            Task { await reload() }
        }
        .onChange(of: search) {
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                await reload()
            }
        }
        .onChange(of: model.dataVersion) { Task { await reload(silent: true) } }
    }

    private var typePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.browsableTypes) { t in
                    Button {
                        Haptics.selection()
                        typeRaw?.wrappedValue = t.rawValue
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

    private var statusChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(StatusFilter.allCases) { s in
                    let count = counts[s.rawValue] ?? 0
                    Button {
                        Haptics.selection()
                        status = s
                    } label: {
                        HStack(spacing: 4) {
                            Text(s.label(for: type))
                            if count > 0 || s == .all {
                                Text("\(count)").foregroundStyle(s == status ? .white.opacity(0.8) : .secondary)
                            }
                        }
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .foregroundStyle(s == status ? .white : .primary)
                        .background(s == status ? AnyShapeStyle((s.status?.color ?? .accentColor).gradient) : AnyShapeStyle(Color(uiColor: .tertiarySystemFill)), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(entries) { entry in
                Button { open(entry) } label: { MediaEntryCell(entry: entry) }
                    .buttonStyle(.plain)
                    .contextMenu { LibraryEntryMenu(entry: entry) }
                    .onAppear { if entry.id == entries.last?.id { loadMore() } }
            }
        }
    }

    private var rows: some View {
        LazyVStack(spacing: 8) {
            ForEach(entries) { entry in
                Button { open(entry) } label: { LibraryRow(entry: entry) }
                    .buttonStyle(.plain)
                    .contextMenu { LibraryEntryMenu(entry: entry) }
                    .onAppear { if entry.id == entries.last?.id { loadMore() } }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                withAnimation(.snappy) { useGrid.toggle() }
            } label: {
                Image(systemName: useGrid ? "list.bullet" : "square.grid.2x2")
            }
            Menu {
                Picker("Sort by", selection: $sort) {
                    ForEach(LibrarySort.allCases) { s in
                        if s != .progress || type != .movie { Text(s.label).tag(s) }
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down.circle")
            }
        }
    }

    private func open(_ entry: MediaEntry) {
        model.open(.media(entry.item.ref))
    }

    private func reload(silent: Bool = false) async {
        guard let api = model.api else { return }
        if !silent { isLoading = true }
        defer { isLoading = false }
        do {
            async let countsTask = try? api.libraryCounts(for: type)
            let result = try await api.library(type: type, status: status, sort: sort, search: search, page: 1)
            withAnimation(.snappy) {
                entries = result.results
            }
            page = 1
            hasNext = result.hasNext
            total = result.total
            error = nil
            if let c = await countsTask { counts = c }
        } catch is CancellationError {
            return
        } catch {
            self.error = error
            if !entries.isEmpty { model.show(error: error) }
        }
        loaded = true
    }

    private func loadMore() {
        guard hasNext, !isLoading, let api = model.api else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                let result = try await api.library(type: type, status: status, sort: sort, search: search, page: page + 1)
                entries += result.results.filter { r in !entries.contains { $0.id == r.id } }
                page = result.page
                hasNext = result.hasNext
            } catch {
                model.show(error: error)
            }
        }
    }
}

struct LibraryRow: View {
    let entry: MediaEntry

    var body: some View {
        HStack(spacing: 12) {
            PosterView(url: entry.item.imageURL, width: 52, cornerRadius: 6, symbol: entry.mediaType.symbol)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                HStack(spacing: 6) {
                    StatusBadge(status: entry.status, type: entry.mediaType, compact: true)
                    if let score = entry.score { ScoreBadge(score: score) }
                    if let repeats = entry.repeats, repeats > 1 {
                        Label("\(repeats)×", systemImage: "repeat").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if entry.mediaType != .movie {
                    HStack(spacing: 8) {
                        if let f = entry.fraction { ProgressBar(fraction: f, tint: entry.status.color, height: 3) }
                        Text(entry.mediaType == .tv && !(entry.lastWatched ?? "").isEmpty ? "Last: \(entry.lastWatched!)" : entry.progressText)
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            .fixedSize()
                    }
                } else if let end = entry.endDate {
                    Text("Watched \(end.formatted(date: .abbreviated, time: .omitted))").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .cardStyle(padding: 10)
    }
}

/// Context menu for quick status changes on library entries.
struct LibraryEntryMenu: View {
    @Environment(AppModel.self) private var model
    let entry: MediaEntry

    var body: some View {
        Section("Set Status") {
            ForEach(TrackStatus.allCases) { status in
                Button {
                    set(status)
                } label: {
                    Label(status.label(for: entry.mediaType), systemImage: status == entry.status ? "checkmark" : status.symbol)
                }
                .disabled(status == entry.status)
            }
        }
        if entry.mediaType.hasProgressField {
            Button { bump() } label: { Label("Progress +1", systemImage: "plus.circle") }
        }
    }

    private func set(_ status: TrackStatus) {
        guard let api = model.api else { return }
        Task {
            do {
                var changes = APIClient.TrackChanges()
                changes.status = status
                let r = try await api.save(type: entry.mediaType, source: entry.item.source, mediaId: entry.item.mediaId,
                                           seasonNumber: entry.item.seasonNumber, instanceId: entry.id, changes: changes)
                Haptics.success()
                model.didMutate(messages: r.messages)
            } catch { model.show(error: error) }
        }
    }

    private func bump() {
        guard let api = model.api else { return }
        Task {
            do {
                let r = try await api.changeProgress(entry: entry, increase: true)
                Haptics.success()
                model.didMutate(messages: r.messages)
            } catch { model.show(error: error) }
        }
    }
}
