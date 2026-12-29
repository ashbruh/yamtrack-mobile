import SwiftUI

/// Sheet to add/remove an item from custom lists.
struct ListsPickerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let ref: MediaRef

    @State private var item: ItemRef?
    @State private var lists: [ListMembership] = []
    @State private var error: Error?
    @State private var loaded = false
    @State private var busy: Set<Int> = []
    @State private var newName = ""
    @State private var creating = false

    var body: some View {
        NavigationStack {
            List {
                if !loaded {
                    ProgressView().frame(maxWidth: .infinity)
                } else if let error {
                    ErrorStateView(error: error) { Task { await load() } }
                } else {
                    Section {
                        if lists.isEmpty {
                            Text("You don't have any lists yet.").foregroundStyle(.secondary)
                        }
                        ForEach(lists) { list in
                            Button { Task { await toggle(list) } } label: {
                                HStack {
                                    Text(list.name).foregroundStyle(.primary)
                                    Spacer()
                                    if busy.contains(list.id) {
                                        ProgressView()
                                    } else {
                                        Image(systemName: list.hasItem ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(list.hasItem ? Color.accentColor : .secondary)
                                            .font(.title3)
                                    }
                                }
                            }
                        }
                    } header: {
                        Text(item?.displayTitle ?? ref.title ?? "").textCase(nil)
                    }
                    Section("New List") {
                        HStack {
                            TextField("List name", text: $newName)
                                .submitLabel(.done)
                                .onSubmit { Task { await create() } }
                            Button("Create") { Task { await create() } }
                                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || creating)
                        }
                    }
                }
            }
            .navigationTitle("Lists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
            .task { await finishing { await load() } }
        }
        .presentationDetents([.medium, .large])
    }

    private func load() async {
        guard let api = model.api else { return }
        do {
            let r = try await api.lists(for: ref)
            item = r.item
            lists = r.lists
            error = nil
        } catch is CancellationError {
            return
        } catch { self.error = error }
        loaded = true
    }

    private func toggle(_ list: ListMembership) async {
        guard let api = model.api, item != nil else { return }
        busy.insert(list.id)
        defer { busy.remove(list.id) }
        do {
            let r = try await api.toggle(ref: ref, listId: list.id, add: !list.hasItem)
            Haptics.selection()
            if let i = lists.firstIndex(where: { $0.id == list.id }) { lists[i].hasItem = r.hasItem }
            model.didMutate()
        } catch { model.show(error: error) }
    }

    private func create() async {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard let api = model.api, !name.isEmpty else { return }
        creating = true
        defer { creating = false }
        do {
            let r = try await api.createList(name: name, description: "")
            newName = ""
            lists.append(ListMembership(id: r.list.id, name: r.list.name, hasItem: false))
            await toggle(lists.last!)
        } catch { model.show(error: error) }
    }
}

struct ListsView: View {
    @Environment(AppModel.self) private var model
    @State private var lists: [CustomListInfo] = []
    @State private var loaded = false
    @State private var error: Error?
    @State private var editing: CustomListInfo?
    @State private var showCreate = false

    var body: some View {
        List {
            if !loaded {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            } else if let error, lists.isEmpty {
                ErrorStateView(error: error) { Task { await load() } }.listRowBackground(Color.clear)
            } else if lists.isEmpty {
                EmptyStateView(title: "No Lists", message: "Create lists to organise your media, and share them with collaborators in Yamtrack.",
                               symbol: "list.bullet.rectangle", actionTitle: "New List") { showCreate = true }
                    .listRowBackground(Color.clear)
            }
            ForEach(lists) { list in
                NavigationLink(value: Route.list(list)) { ListRow(list: list) }
                    .swipeActions {
                        if list.isOwner ?? false {
                            Button(role: .destructive) { Task { await delete(list) } } label: { Label("Delete", systemImage: "trash") }
                        }
                        Button { editing = list } label: { Label("Edit", systemImage: "pencil") }.tint(.orange)
                    }
            }
        }
        .navigationTitle("Lists")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showCreate = true } label: { Image(systemName: "plus") }
            }
        }
        .refreshable { await finishing { await load() } }
        .task { await finishing { await load() } }
        .onChange(of: model.dataVersion) { Task { await load() } }
        .sheet(isPresented: $showCreate) { ListEditorSheet(list: nil) }
        .sheet(item: $editing) { ListEditorSheet(list: $0) }
    }

    private func load() async {
        guard let api = model.api else { return }
        do {
            lists = try await api.lists().lists
            error = nil
        } catch is CancellationError {
            return
        } catch { self.error = error }
        loaded = true
    }

    private func delete(_ list: CustomListInfo) async {
        guard let api = model.api else { return }
        do {
            _ = try await api.deleteList(id: list.id)
            withAnimation { lists.removeAll { $0.id == list.id } }
            Haptics.warning()
        } catch { model.show(error: error) }
    }
}

struct ListRow: View {
    let list: CustomListInfo

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                ForEach(Array((list.images ?? []).prefix(3).enumerated().reversed()), id: \.offset) { index, image in
                    PosterView(url: URL.poster(image), width: 40, cornerRadius: 5)
                        .offset(x: CGFloat(index) * 8)
                        .shadow(radius: 2)
                }
                if (list.images ?? []).isEmpty {
                    RoundedRectangle(cornerRadius: 6).fill(.quaternary).frame(width: 40, height: 60)
                        .overlay(Image(systemName: "list.bullet").foregroundStyle(.secondary))
                }
            }
            .frame(width: 60, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(list.name).font(.headline)
                if let d = list.description, !d.isEmpty {
                    Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text("\(list.itemCount ?? 0) items")
                    if !(list.isOwner ?? true), let owner = list.owner { Text("· by \(owner)") }
                    if let c = list.collaborators, !c.isEmpty { Label("\(c.count)", systemImage: "person.2") }
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

struct ListEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let list: CustomListInfo?
    @State private var name = ""
    @State private var description = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                TextField("Description", text: $description, axis: .vertical).lineLimit(2...6)
            }
            .navigationTitle(list == nil ? "New List" : "Edit List")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .fontWeight(.semibold)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || saving)
                }
            }
            .onAppear { name = list?.name ?? ""; description = list?.description ?? "" }
        }
        .presentationDetents([.medium])
    }

    private func save() async {
        guard let api = model.api else { return }
        saving = true
        defer { saving = false }
        do {
            if let list {
                _ = try await api.updateList(id: list.id, name: name, description: description)
            } else {
                _ = try await api.createList(name: name, description: description)
            }
            Haptics.success()
            model.didMutate()
            dismiss()
        } catch { model.show(error: error) }
    }
}

struct ListDetailView: View {
    @Environment(AppModel.self) private var model
    let info: CustomListInfo

    @State private var items: [MediaCard] = []
    @State private var list: CustomListInfo?
    @State private var page = 1
    @State private var hasNext = false
    @State private var loaded = false
    @State private var error: Error?
    @State private var sort = "date_added"
    @State private var filter: MediaType?

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 14, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let d = (list ?? info).description, !d.isEmpty {
                    Text(d).font(.callout).foregroundStyle(.secondary)
                }
                if !loaded {
                    LoadingView().padding(.top, 60)
                } else if let error, items.isEmpty {
                    ErrorStateView(error: error) { Task { await load() } }
                } else if items.isEmpty {
                    EmptyStateView(title: "Empty List", message: "Add titles from their detail page using the list button.", symbol: "text.badge.plus")
                } else {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(items) { card in
                            Button { model.open(.media(card.ref)) } label: { MediaCardCell(card: card, showType: true) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) { Task { await remove(card) } } label: {
                                        Label("Remove from List", systemImage: "minus.circle")
                                    }
                                }
                                .onAppear { if card.id == items.last?.id { Task { await loadMore() } } }
                        }
                    }
                }
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle((list ?? info).name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: $sort) {
                        Text("Date Added").tag("date_added")
                        Text("Title").tag("title")
                        Text("Media Type").tag("media_type")
                    }
                    Picker("Type", selection: $filter) {
                        Text("All Types").tag(MediaType?.none)
                        ForEach(MediaType.allCases.filter { $0 != .episode }) { Text($0.pluralLabel).tag(MediaType?.some($0)) }
                    }
                } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
            }
        }
        .task { await finishing { await load() } }
        .refreshable { await finishing { await load() } }
        .onChange(of: sort) { Task { await load() } }
        .onChange(of: filter) { Task { await load() } }
        .onChange(of: model.dataVersion) { Task { await load() } }
    }

    private func load() async {
        guard let api = model.api else { return }
        do {
            let r = try await api.listDetail(id: info.id, page: 1, sort: sort, mediaType: filter)
            list = r.list
            withAnimation(.snappy) { items = r.results }
            page = 1
            hasNext = r.hasNext
            error = nil
        } catch is CancellationError {
            return
        } catch { self.error = error }
        loaded = true
    }

    private func loadMore() async {
        guard hasNext, let api = model.api else { return }
        hasNext = false
        if let r = try? await api.listDetail(id: info.id, page: page + 1, sort: sort, mediaType: filter) {
            items += r.results
            page = r.page
            hasNext = r.hasNext
        }
    }

    private func remove(_ card: MediaCard) async {
        guard let api = model.api else { return }
        do {
            _ = try await api.toggle(ref: card.ref, listId: info.id, add: false)
            withAnimation { items.removeAll { $0.id == card.id } }
            Haptics.tap()
        } catch { model.show(error: error) }
    }
}

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    let ref: MediaRef
    let type: MediaType

    @State private var entries: [HistoryEntry] = []
    @State private var total = 0
    @State private var loaded = false
    @State private var error: Error?

    var body: some View {
        List {
            if !loaded {
                ProgressView().frame(maxWidth: .infinity)
            } else if let error {
                ErrorStateView(error: error) { Task { await load() } }
            } else if entries.isEmpty {
                EmptyStateView(title: "No History", message: "Changes you make to this entry are recorded here.", symbol: "clock")
            }
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(entry.date.formatted(date: .abbreviated, time: .shortened)).font(.subheadline.weight(.semibold))
                        Spacer()
                        if total > 1, let n = entry.entryNumber {
                            Text("Entry \(n)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(Array(entry.changes.enumerated()), id: \.offset) { _, change in
                        Label(change.description ?? change.field ?? "", systemImage: icon(for: change.field))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .swipeActions {
                    Button(role: .destructive) { Task { await delete(entry) } } label: { Label("Delete", systemImage: "trash") }
                }
            }
        }
        .navigationTitle("History")
        .task { await finishing { await load() } }
        .refreshable { await finishing { await load() } }
    }

    private func icon(for field: String?) -> String {
        switch field {
        case "status": "flag"
        case "score": "star"
        case "progress": "chart.bar"
        case "start_date": "play"
        case "end_date": "flag.checkered"
        case "notes": "note.text"
        default: "pencil"
        }
    }

    private func load() async {
        guard let api = model.api else { return }
        do {
            let r = try await api.history(ref, type: type)
            entries = r.history
            total = r.totalEntries
            error = nil
        } catch is CancellationError {
            return
        } catch { self.error = error }
        loaded = true
    }

    private func delete(_ entry: HistoryEntry) async {
        guard let api = model.api else { return }
        do {
            _ = try await api.deleteHistory(type: type, historyId: entry.id)
            withAnimation { entries.removeAll { $0.id == entry.id } }
        } catch { model.show(error: error) }
    }
}
