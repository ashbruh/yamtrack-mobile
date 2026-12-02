import SwiftUI

struct CalendarView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("calendar.filter") private var filterRaw = "all"
    @AppStorage("calendar.showPast") private var showPast = false

    @State private var events: [EventInfo] = []
    @State private var error: Error?
    @State private var loaded = false
    @State private var selectedDay: Date = Calendar.current.startOfDay(for: .now)
    @State private var weekOffset = 0
    @State private var refreshing = false

    private let calendar = Calendar.current
    private var filter: MediaType? { MediaType(rawValue: filterRaw) }

    private var filtered: [EventInfo] {
        let today = calendar.startOfDay(for: .now)
        return events.filter {
            !$0.dateUnknown && (filter == nil || $0.parentType == filter)
                && (showPast || displayDate($0) >= today)
        }
    }

    private var days: [(Date, [EventInfo])] {
        let grouped = Dictionary(grouping: filtered) { calendar.startOfDay(for: displayDate($0)) }
        return grouped.keys.sorted().map { ($0, grouped[$0]!.sorted { displayDate($0) < displayDate($1) }) }
    }

    /// Date-only releases are stored at noon UTC; show them on their UTC calendar day.
    private func displayDate(_ e: EventInfo) -> Date {
        guard e.timeUnknown else { return e.datetime }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let c = utc.dateComponents([.year, .month, .day], from: e.datetime)
        return calendar.date(from: DateComponents(year: c.year, month: c.month, day: c.day, hour: 23, minute: 59)) ?? e.datetime
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                Section {
                    WeekStrip(selected: $selectedDay, weekOffset: $weekOffset, eventDays: Set(days.map(\.0))) { day in
                        withAnimation { proxy.scrollTo(nearestDay(to: day), anchor: .top) }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }

                if !loaded && error == nil {
                    ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                } else if let error, events.isEmpty {
                    ErrorStateView(error: error) { Task { await load() } }.listRowBackground(Color.clear)
                } else if days.isEmpty {
                    EmptyStateView(title: "No Upcoming Releases",
                                   message: "Episodes of the shows and anime you track will show up here.",
                                   symbol: "calendar.badge.clock")
                        .listRowBackground(Color.clear)
                }

                ForEach(days, id: \.0) { day, items in
                    Section {
                        ForEach(items) { event in
                            Button { open(event) } label: { CalendarRow(event: event) }
                                .buttonStyle(.plain)
                        }
                    } header: {
                        DayHeader(date: day, count: items.count)
                    }
                    .id(day)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Calendar")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Today") {
                        selectedDay = calendar.startOfDay(for: .now)
                        weekOffset = 0
                        withAnimation { proxy.scrollTo(nearestDay(to: selectedDay), anchor: .top) }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Picker("Show", selection: $filterRaw) {
                            Text("Everything").tag("all")
                            ForEach([MediaType.tv, .anime, .movie]) { Label($0.pluralLabel, systemImage: $0.symbol).tag($0.rawValue) }
                        }
                        Toggle(isOn: $showPast) { Label("Show Recently Aired", systemImage: "clock.arrow.circlepath") }
                        Divider()
                        Button { Task { await reloadOnServer() } } label: {
                            Label("Refresh Release Dates on Server", systemImage: "arrow.triangle.2.circlepath")
                        }
                    } label: {
                        Image(systemName: refreshing ? "hourglass" : "line.3.horizontal.decrease.circle")
                    }
                }
            }
            .refreshable { await load() }
            .task {
                await load()
                if let target = nearestDay(to: selectedDay) {
                    proxy.scrollTo(target, anchor: .top)
                }
            }
            .onChange(of: model.dataVersion) { Task { await load() } }
        }
    }

    private func nearestDay(to day: Date) -> Date? {
        days.map(\.0).first { $0 >= day } ?? days.last?.0
    }

    private func open(_ event: EventInfo) {
        guard let item = event.item else { return }
        if item.mediaType == .season, let s = item.seasonNumber {
            model.open(.season(MediaRef(source: item.source, mediaType: .tv, mediaId: item.mediaId, title: item.title, image: item.image), s))
        } else {
            model.open(.media(item.ref))
        }
    }

    private func load() async {
        guard let api = model.api else { return }
        let now = Date()
        let start = calendar.date(byAdding: .day, value: -14, to: now)!
        let end = calendar.date(byAdding: .day, value: 90, to: now)!
        do {
            let response = try await api.calendar(from: start, to: end)
            withAnimation(.snappy) { events = response.events }
            error = nil
        } catch {
            self.error = error
        }
        loaded = true
    }

    private func reloadOnServer() async {
        guard let api = model.api else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            _ = try await api.reloadCalendar()
            model.show(.info, "Yamtrack is refreshing release dates. This can take a minute.")
            try? await Task.sleep(for: .seconds(12))
            await load()
            await NotificationScheduler.shared.refresh(reason: "calendar-reload")
        } catch {
            model.show(error: error)
        }
    }
}

private struct DayHeader: View {
    let date: Date
    let count: Int

    var body: some View {
        HStack {
            Text(title).font(.subheadline.weight(.bold)).foregroundStyle(isToday ? Color.accentColor : .primary)
            Spacer()
            Text("\(count) release\(count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
        }
        .textCase(nil)
    }

    private var isToday: Bool { Calendar.current.isDateInToday(date) }

    private var title: String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today · " + date.formatted(.dateTime.month().day()) }
        if cal.isDateInTomorrow(date) { return "Tomorrow · " + date.formatted(.dateTime.month().day()) }
        if cal.isDateInYesterday(date) { return "Yesterday · " + date.formatted(.dateTime.month().day()) }
        return date.formatted(.dateTime.weekday(.wide).month().day())
    }
}

struct CalendarRow: View {
    let event: EventInfo

    var body: some View {
        HStack(spacing: 12) {
            PosterView(url: event.item?.imageURL, width: 46, cornerRadius: 6, symbol: event.parentType.symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.item?.title ?? event.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    if let ep = event.episodeLabel { Text(ep) }
                    TypeChip(type: event.parentType)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let status = event.tracking?.status {
                    StatusBadge(status: status, type: event.parentType, compact: true)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(event.timeUnknown ? "All day" : event.datetime.formatted(date: .omitted, time: .shortened))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(event.datetime < .now && !event.timeUnknown ? .secondary : .primary)
                if event.datetime > .now {
                    Text(Formatters.countdown(to: event.datetime, timeUnknown: event.timeUnknown))
                        .font(.caption2).foregroundStyle(.orange)
                } else if !event.timeUnknown {
                    Text("Aired").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

/// Horizontal week selector with dots on days that have releases.
struct WeekStrip: View {
    @Binding var selected: Date
    @Binding var weekOffset: Int
    let eventDays: Set<Date>
    var onSelect: (Date) -> Void

    private let calendar = Calendar.current

    private var weekDays: [Date] {
        let today = calendar.startOfDay(for: .now)
        let startOfWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let base = calendar.date(byAdding: .weekOfYear, value: weekOffset, to: startOfWeek)!
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: base) }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button { weekOffset -= 1 } label: { Image(systemName: "chevron.left") }
                Spacer()
                Text(weekDays.count > 3 ? weekDays[3].formatted(.dateTime.month(.wide).year()) : "")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button { weekOffset += 1 } label: { Image(systemName: "chevron.right") }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 6)

            HStack(spacing: 4) {
                ForEach(weekDays, id: \.self) { day in
                    let isSelected = calendar.isDate(day, inSameDayAs: selected)
                    let isToday = calendar.isDateInToday(day)
                    Button {
                        Haptics.selection()
                        selected = day
                        onSelect(day)
                    } label: {
                        VStack(spacing: 4) {
                            Text(day.formatted(.dateTime.weekday(.narrow)))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                            Text(day.formatted(.dateTime.day()))
                                .font(.callout.weight(isToday || isSelected ? .bold : .regular))
                                .foregroundStyle(isSelected ? .white : (isToday ? Color.accentColor : .primary))
                            Circle()
                                .fill(eventDays.contains(day) ? (isSelected ? Color.white : Color.accentColor) : .clear)
                                .frame(width: 5, height: 5)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.gradient)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .gesture(DragGesture(minimumDistance: 30).onEnded { value in
            if value.translation.width < -40 { withAnimation { weekOffset += 1 } }
            if value.translation.width > 40 { withAnimation { weekOffset -= 1 } }
        })
    }
}
