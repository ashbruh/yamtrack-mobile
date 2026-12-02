import SwiftUI

// MARK: - Posters

struct PosterView: View {
    let url: URL?
    var width: CGFloat? = nil
    var cornerRadius: CGFloat = 10
    var symbol: String = "film"

    var body: some View {
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay { RemoteImage(url, placeholderSymbol: symbol) }
            .frame(width: width)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
            }
    }
}

struct StillView: View {
    let url: URL?
    var cornerRadius: CGFloat = 8

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay { RemoteImage(url, placeholderSymbol: "tv") }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

// MARK: - Badges

struct StatusBadge: View {
    let status: TrackStatus
    var type: MediaType = .tv
    var compact = false

    var body: some View {
        Label(status.label(for: type), systemImage: status.symbol)
            .labelStyle(.titleAndIcon)
            .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.vertical, compact ? 3 : 4)
            .foregroundStyle(status.color)
            .background(status.color.opacity(0.15), in: Capsule())
    }
}

/// Tiny status dot for poster corners.
struct StatusDot: View {
    let status: TrackStatus
    var body: some View {
        Image(systemName: status.symbol)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white, status.color)
            .padding(3)
            .background(.ultraThinMaterial, in: Circle())
    }
}

struct ScoreBadge: View {
    let score: Double
    var label: String? = nil

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "star.fill").foregroundStyle(.yellow)
            Text(score.formatted(.number.precision(.fractionLength(score.rounded() == score ? 0 : 1))))
                .monospacedDigit()
            if let label { Text(label).foregroundStyle(.secondary) }
        }
        .font(.caption.weight(.semibold))
    }
}

struct ProgressBar: View {
    let fraction: Double
    var tint: Color = .accentColor
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(tint.gradient)
                    .frame(width: max(height, geo.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: height)
        .animation(.spring(duration: 0.4), value: fraction)
    }
}

struct TypeChip: View {
    let type: MediaType
    var body: some View {
        Label(type.label, systemImage: type.symbol)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .foregroundStyle(type.tint)
            .background(type.tint.opacity(0.14), in: Capsule())
    }
}

// MARK: - States

struct EmptyStateView: View {
    let title: String
    let message: String
    var symbol: String = "tray"
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message)
        } actions: {
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.borderedProminent)
            }
        }
    }
}

struct ErrorStateView: View {
    let error: Error
    var retry: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't Load", systemImage: "wifi.exclamationmark")
        } description: {
            Text(error.localizedDescription)
        } actions: {
            if let retry {
                Button("Try Again", action: retry).buttonStyle(.borderedProminent)
            }
        }
    }
}

struct LoadingView: View {
    var label: String = "Loading…"
    var body: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Toasts

struct ToastOverlay: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 8) {
            ForEach(model.toasts) { toast in
                ToastView(toast: toast)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture {
                        withAnimation { model.toasts.removeAll { $0.id == toast.id } }
                    }
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.top, 4)
        .allowsHitTesting(!model.toasts.isEmpty)
    }
}

struct ToastView: View {
    let toast: Toast

    private var icon: (String, Color) {
        switch toast.style {
        case .success: ("checkmark.circle.fill", .green)
        case .info: ("info.circle.fill", .blue)
        case .warning: ("exclamationmark.triangle.fill", .orange)
        case .error: ("xmark.octagon.fill", .red)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon.0).foregroundStyle(icon.1).font(.title3)
            Text(toast.message)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}

// MARK: - Layout helpers

struct SectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var symbol: String? = nil
    var tint: Color = .primary
    var action: (() -> Void)? = nil
    var actionTitle = "See All"

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            if let symbol {
                Image(systemName: symbol).foregroundStyle(tint).font(.headline)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.title3.weight(.bold))
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let action {
                Button(actionTitle, action: action).font(.subheadline.weight(.medium))
            }
        }
    }
}

/// Wrapping horizontal layout for tags.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0; y += rowHeight + spacing; rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX; y += rowHeight + spacing; rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct TagView: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.thinMaterial, in: Capsule())
    }
}

// MARK: - Cards

/// Poster grid cell for search results, recommendations and list items.
struct MediaCardCell: View {
    let card: MediaCard
    var showType = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PosterView(url: URL.poster(card.image), symbol: card.mediaType.symbol)
                .overlay(alignment: .topTrailing) {
                    if let tracked = card.tracked {
                        StatusDot(status: tracked.status).padding(5)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(card.seasonTitle ?? card.title ?? "Untitled")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    if showType { Image(systemName: card.mediaType.symbol).foregroundStyle(card.mediaType.tint) }
                    if let year = card.yearText ?? card.firstAirDate.map({ String($0.prefix(4)) }) {
                        Text(year)
                    }
                    if let score = card.tracked?.score { Text("★ \(score.formatted())") }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Poster cell for a tracked library entry.
struct MediaEntryCell: View {
    let entry: MediaEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PosterView(url: entry.item.imageURL, symbol: entry.mediaType.symbol)
                .overlay(alignment: .topTrailing) { StatusDot(status: entry.status).padding(5) }
                .overlay(alignment: .bottom) {
                    if let f = entry.fraction, entry.mediaType != .movie {
                        ProgressBar(fraction: f, tint: entry.status.color, height: 3)
                            .padding(.horizontal, 6).padding(.bottom, 6)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.item.title).font(.footnote.weight(.semibold)).lineLimit(2)
                HStack(spacing: 6) {
                    if entry.mediaType != .movie { Text(entry.progressText).monospacedDigit() }
                    if let score = entry.score { Text("★ \(score.formatted())") }
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Formatting

enum Formatters {
    static func airTime(_ event: EventInfo) -> String {
        if event.dateUnknown { return "Date TBA" }
        if event.timeUnknown { return event.datetime.formatted(.dateTime.weekday(.abbreviated).month().day()) }
        return event.datetime.formatted(.dateTime.weekday(.abbreviated).month().day().hour().minute())
    }

    static func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: .now)
    }

    /// "in 2h 14m", "in 3 days", "now"
    static func countdown(to date: Date, timeUnknown: Bool = false) -> String {
        let interval = date.timeIntervalSinceNow
        if timeUnknown {
            let cal = Calendar.current
            if cal.isDateInToday(date) { return "Today" }
            if cal.isDateInTomorrow(date) { return "Tomorrow" }
            let days = cal.dateComponents([.day], from: cal.startOfDay(for: .now), to: cal.startOfDay(for: date)).day ?? 0
            return days > 0 ? "in \(days) days" : relative(date)
        }
        if interval <= 0 { return interval > -3600 ? "Out now" : relative(date) }
        let minutes = Int(interval / 60)
        if minutes < 60 { return "in \(max(minutes, 1))m" }
        let hours = minutes / 60
        if hours < 24 { return "in \(hours)h \(minutes % 60)m" }
        let days = hours / 24
        return days == 1 ? "in 1 day" : "in \(days) days"
    }

    static func humanize(_ key: String) -> String {
        var out = ""
        for (i, ch) in key.replacingOccurrences(of: "_", with: " ").enumerated() {
            if ch.isUppercase && i > 0 { out.append(" ") }
            out.append(ch)
        }
        return out.prefix(1).uppercased() + out.dropFirst().lowercased()
    }
}

extension View {
    /// Standard card background used across the app.
    func cardStyle(padding: CGFloat = 14) -> some View {
        self.padding(padding)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
