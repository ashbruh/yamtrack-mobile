import SwiftUI

/// Full tracking editor: status, score, progress, dates and notes.
struct TrackEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let type: MediaType
    let source: String
    let mediaId: String
    let seasonNumber: Int?
    let title: String
    let maxProgress: Int?
    let entry: MediaEntry?
    let newEntry: Bool
    let initialStatus: TrackStatus?

    @State private var status: TrackStatus = .planning
    @State private var hasScore = false
    @State private var score: Double = 7
    @State private var progress: Int = 0
    @State private var hasStart = false
    @State private var startDate = Date()
    @State private var hasEnd = false
    @State private var endDate = Date()
    @State private var notes = ""
    @State private var saving = false
    @State private var confirmDelete = false
    @State private var errorText: String?

    private var isNew: Bool { entry == nil || newEntry }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Status", selection: $status) {
                        ForEach(TrackStatus.allCases) { s in
                            Label(s.label(for: type), systemImage: s.symbol).tag(s)
                        }
                    }
                    .pickerStyle(.navigationLink)
                    .onChange(of: status) { _, new in statusChanged(new) }
                } header: {
                    Text(title).textCase(nil).font(.headline).foregroundStyle(.primary)
                }

                Section("Score") {
                    Toggle("Rate this", isOn: $hasScore.animation())
                    if hasScore {
                        VStack(spacing: 8) {
                            HStack {
                                ForEach(1...5, id: \.self) { star in
                                    Image(systemName: starSymbol(star))
                                        .foregroundStyle(.yellow)
                                        .font(.title2)
                                        .onTapGesture {
                                            Haptics.selection()
                                            score = Double(star * 2)
                                        }
                                }
                                Spacer()
                                Text(score.formatted(.number.precision(.fractionLength(score.rounded() == score ? 0 : 1))))
                                    .font(.title2.weight(.bold).monospacedDigit())
                                Text("/ 10").foregroundStyle(.secondary)
                            }
                            Slider(value: $score, in: 0...10, step: 0.5)
                                .onChange(of: score) { Haptics.selection() }
                        }
                        .padding(.vertical, 4)
                    }
                }

                if type.hasProgressField {
                    Section("Progress") {
                        Stepper(value: $progress, in: 0...(maxProgress.flatMap { $0 > 0 ? $0 : nil } ?? 100_000)) {
                            HStack {
                                Text(type == .game ? "Minutes played" : "Episodes")
                                Spacer()
                                TextField("0", value: $progress, format: .number)
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 70)
                                    .monospacedDigit()
                                if let max = maxProgress, max > 0 {
                                    Text("/ \(max)").foregroundStyle(.secondary)
                                }
                            }
                        }
                        if let max = maxProgress, max > 0, progress < max {
                            Button("Set to \(max) (finished)") { progress = max; status = .completed }
                        }
                    }
                }

                if type.hasDateFields {
                    Section("Dates") {
                        Toggle("Started", isOn: $hasStart.animation())
                        if hasStart {
                            DatePicker("Start date", selection: $startDate)
                        }
                        Toggle("Finished", isOn: $hasEnd.animation())
                        if hasEnd {
                            DatePicker("End date", selection: $endDate, in: (hasStart ? startDate : .distantPast)...)
                        }
                    }
                }

                Section("Notes") {
                    TextField("Add any notes or comments…", text: $notes, axis: .vertical)
                        .lineLimit(3...10)
                }

                if type == .tv || type == .season {
                    Section {
                        Text(type == .tv
                             ? "Marking a show Completed marks every aired episode as watched. Yamtrack handles season statuses automatically."
                             : "Marking a season Completed marks all its aired episodes as watched.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }

                if let errorText {
                    Section { Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }

                if !isNew {
                    Section {
                        Button("Remove from Library", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? (newEntry ? "New Entry" : "Track") : "Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else {
                        Button("Save") { Task { await save() } }.fontWeight(.semibold)
                    }
                }
            }
            .confirmationDialog("Remove this entry?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { Task { await delete() } }
            } message: {
                Text("Your tracking data and history for this entry will be deleted from Yamtrack.")
            }
            .onAppear(perform: populate)
            .interactiveDismissDisabled(saving)
        }
    }

    private func starSymbol(_ star: Int) -> String {
        let value = score / 2
        if value >= Double(star) { return "star.fill" }
        if value >= Double(star) - 0.5 { return "star.leadinghalf.filled" }
        return "star"
    }

    private func populate() {
        if let entry, !newEntry {
            status = entry.status
            if let s = entry.score { hasScore = true; score = s }
            progress = entry.progress
            if let d = entry.startDate { hasStart = true; startDate = d }
            if let d = entry.endDate { hasEnd = true; endDate = d }
            notes = entry.notes ?? ""
        } else {
            status = initialStatus ?? (type == .movie ? .completed : .inProgress)
            statusChanged(status)
        }
    }

    private func statusChanged(_ new: TrackStatus) {
        guard type.hasDateFields else { return }
        if new == .completed && !hasEnd {
            hasEnd = true
            endDate = Date()
            if let max = maxProgress, max > 0, type.hasProgressField { progress = max }
        }
        if new == .inProgress && !hasStart && isNew {
            hasStart = true
            startDate = Date()
        }
    }

    private func save() async {
        guard let api = model.api else { return }
        saving = true
        errorText = nil
        defer { saving = false }
        var changes = APIClient.TrackChanges()
        changes.status = status
        changes.score = .some(hasScore ? score : nil)
        if type.hasProgressField { changes.progress = progress }
        if type.hasDateFields {
            changes.startDate = .some(hasStart ? startDate : nil)
            changes.endDate = .some(hasEnd ? endDate : nil)
        }
        changes.notes = notes
        changes.newEntry = newEntry
        do {
            let response = try await api.save(type: type, source: source, mediaId: mediaId, seasonNumber: seasonNumber,
                                              instanceId: newEntry ? nil : entry?.id, changes: changes)
            Haptics.success()
            model.didMutate(messages: response.messages)
            dismiss()
        } catch {
            Haptics.error()
            errorText = error.localizedDescription
        }
    }

    private func delete() async {
        guard let api = model.api, let entry else { return }
        saving = true
        defer { saving = false }
        do {
            let r = try await api.deleteEntry(type: type, source: source, mediaId: mediaId, seasonNumber: seasonNumber, instanceId: entry.id)
            Haptics.warning()
            model.didMutate(messages: r.messages)
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
