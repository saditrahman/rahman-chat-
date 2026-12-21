import Charts
import MapKit
import SwiftUI

struct FamilyMapScreen: View {
    @EnvironmentObject private var store: ChatStore
    @ObservedObject var tracker: JourneyTracker
    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition = .automatic
    @State private var initialFit = false
    @State private var confirmShare = false
    @State private var followingDriver: String?

    private var members: [Member] { store.users.filter { $0.key != nil } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Map(position: $camera) {
                    ForEach(members) { member in
                        if let position = store.family[member.id], let point = position.livePoint {
                            Annotation(member.name, coordinate: point.coordinate) {
                                VStack(spacing: 3) {
                                    MemberAvatar(member: member, size: 32)
                                        .padding(3).background(.background, in: Circle())
                                    if position.driving {
                                        Text(position.drivingLabel).font(.caption2.bold())
                                            .padding(5).background(.regularMaterial, in: Capsule())
                                    }
                                }
                            }
                        }
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if !store.family.values.compactMap(\.livePoint).isEmpty {
                        Button {
                            followingDriver = nil
                            fit()
                        } label: { Image(systemName: "scope").padding(11) }
                            .buttonStyle(.borderedProminent).padding(12)
                            .accessibilityLabel("Fit shared locations")
                    }
                }
                .overlay(alignment: .center) {
                    if store.family.values.compactMap(\.livePoint).isEmpty {
                        Label("No live locations shared", systemImage: "location.slash")
                            .font(.subheadline.weight(.semibold)).padding(12)
                            .background(.regularMaterial, in: Capsule()).allowsHitTesting(false)
                    }
                }
                .frame(minHeight: 220)
                List {
                    Section {
                        Button {
                            if tracker.sharingLocation { tracker.setLiveLocation(false) }
                            else { confirmShare = true }
                        } label: {
                            Label(tracker.sharingLocation ? "Stop sharing my location" : "Share my live location",
                                  systemImage: tracker.sharingLocation ? "location.slash" : "location.fill")
                        }
                    } footer: {
                        Text(tracker.sharingLocation
                             ? "Your circle can see your current location, including while the app is in the background."
                             : "Only members who choose to share appear on the map.")
                    }
                    Section("Family") {
                        ForEach(members) { member in
                            let position = store.family[member.id]
                            HStack {
                                MemberAvatar(member: member, size: 30)
                                Text(member.name)
                                Spacer()
                                if position?.driving == true {
                                    if let position, position.livePoint != nil {
                                        Button {
                                            followingDriver = followingDriver == member.id ? nil : member.id
                                            updateFollow()
                                        } label: {
                                            Label(position.drivingLabel,
                                                  systemImage: followingDriver == member.id ? "location.fill" : "steeringwheel")
                                                .foregroundStyle(Palette.blue)
                                        }
                                        .buttonStyle(.borderless)
                                        .accessibilityHint(followingDriver == member.id ? "Stops following on the map" : "Follows this driver on the map")
                                    } else {
                                        Text("Driving · waiting for GPS").foregroundStyle(Palette.muted)
                                    }
                                } else if position?.livePoint != nil {
                                    Label("Sharing", systemImage: "location.fill").foregroundStyle(Palette.muted)
                                }
                            }.font(.subheadline)
                        }
                    }
                }.listStyle(.insetGrouped)
            }
            .navigationTitle("Family Map")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .confirmationDialog("Share live location with your family?", isPresented: $confirmShare, titleVisibility: .visible) {
            Button("Start sharing") { tracker.setLiveLocation(true) }
        } message: {
            Text("Everyone in the activated circle can see your location until you stop sharing. The latest point expires if updates stop.")
        }
        .task {
            store.setFamilyMapVisible(true)
            defer { store.setFamilyMapVisible(false) }
            try? await store.refreshFamily()
            fitOnce()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                fitOnce()
            }
        }
        .onChange(of: store.family) { _, _ in
            fitOnce()
            updateFollow()
        }
    }

    private func updateFollow() {
        guard let followingDriver else { return }
        guard let position = store.family[followingDriver], position.driving else {
            self.followingDriver = nil
            return
        }
        guard let point = position.livePoint else { return }
        withAnimation(.easeInOut(duration: 0.35)) {
            camera = .region(MKCoordinateRegion(center: point.coordinate,
                                               latitudinalMeters: 1500, longitudinalMeters: 1500))
        }
    }

    private func fitOnce() {
        guard !initialFit, !store.family.values.compactMap(\.livePoint).isEmpty else { return }
        fit()
        initialFit = true
    }

    private func fit() {
        let coordinates = store.family.values.compactMap { $0.point?.coordinate }
        if let rect = mapBounds(coordinates) { camera = .rect(rect) }
    }
}

struct GarageScreen: View {
    @EnvironmentObject private var store: ChatStore
    @ObservedObject var tracker: JourneyTracker
    @Environment(\.dismiss) private var dismiss
    @State private var car = FamilyCar.d90
    @State private var records: [DriveRecord] = []
    @State private var setup = false
    @State private var confirmCancel = false
    @State private var editing: DriveRecord?
    @State private var loading = true
    @State private var loadError: String?
    @State private var deletion: DriveRecord?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    Picker("Vehicle", selection: $car) {
                        ForEach(FamilyCar.allCases) { option in Text(option.title).tag(option) }
                    }.pickerStyle(.segmented)

                    if let drive = tracker.draft { activeCard(drive) }
                    else { vehicleCard }

                    Text("Drive history").font(.headline)
                    if loading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if let loadError {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(loadError).font(.footnote).foregroundStyle(Palette.muted)
                            Button("Retry") { Task { await load() } }
                        }
                    } else if records.isEmpty {
                        Text("Your saved drives will appear here.").font(.subheadline).foregroundStyle(Palette.muted)
                    }
                    ForEach(records) { drive in
                        HStack(spacing: 9) {
                            Button { editing = drive } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "map.fill").font(.title3).foregroundStyle(Palette.blue)
                                        .padding(10).background(Palette.wash, in: RoundedRectangle(cornerRadius: 10))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(drive.car.title).font(.subheadline.bold()).foregroundStyle(Palette.ink)
                                        Text(drive.started.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption).foregroundStyle(Palette.muted)
                                    }
                                    Spacer()
                                    Text(drive.travelled / 1000, format: .number.precision(.fractionLength(1)))
                                        .font(.subheadline.weight(.semibold))
                                    Text("km").font(.caption)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Menu {
                                Button("Edit drive", systemImage: "pencil") { editing = drive }
                                Button("Delete drive", systemImage: "trash", role: .destructive) { deletion = drive }
                            } label: {
                                Image(systemName: "ellipsis").padding(8)
                            }.accessibilityLabel("Drive options")
                        }.padding(9).background(.white, in: RoundedRectangle(cornerRadius: 13))
                    }
                }.padding(16)
            }
            .background(Palette.wash)
            .navigationTitle("Garage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable { await load() }
            .task { await load() }
            .sheet(isPresented: $setup) { DriveStartScreen(car: car, tracker: tracker) }
            .sheet(item: $editing) { drive in
                DriveEditor(drive: drive, isDraft: tracker.draft?.id == drive.id) { saved in
                    tracker.retain(saved)
                    try await store.saveDrive(saved)
                    if tracker.draft?.id == saved.id { tracker.clearDraft() }
                    records.removeAll { $0.id == saved.id }
                    records.append(saved)
                    records.sort { $0.started > $1.started }
                    loadError = nil
                }
            }
            .confirmationDialog("Discard this drive?", isPresented: $confirmCancel, titleVisibility: .visible) {
                Button("Discard drive", role: .destructive) { tracker.clearDraft() }
            }
            .confirmationDialog("Delete saved drive?", isPresented: Binding(
                get: { deletion != nil }, set: { if !$0 { deletion = nil } }
            ), titleVisibility: .visible, presenting: deletion) { drive in
                Button("Delete drive", role: .destructive) {
                    store.perform {
                        try await store.deleteDrive(drive)
                        records.removeAll { $0.id == drive.id }
                    }
                }
            }
        }
    }

    private var vehicleCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(car.title).font(.title2.bold())
                Spacer()
                Text(car.year).font(.subheadline.monospacedDigit()).foregroundStyle(Palette.muted)
            }
            GeometryReader { geometry in
                Image(car.rawValue)
                    .resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
                .frame(height: 172)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("Reference photo of the \(car.title)")
            Link(car == .d90 ? "2022 D90 reference photo · 750h+" : "Reference photo · TTTNIS",
                 destination: car == .d90
                    ? URL(string: "https://commons.wikimedia.org/wiki/File:2022_LDV_D90_(SV9A)_Executive_wagon_(2023-12-03).jpg")!
                    : URL(string: "https://commons.wikimedia.org/wiki/File:2022_Toyota_Corolla_Touring_G.jpg")!)
                .font(.caption2)
            Button { setup = true } label: { Label("Start a drive", systemImage: "location.fill") }
                .buttonStyle(PrimaryButton())
        }.padding(15).background(.white, in: RoundedRectangle(cornerRadius: 18))
    }

    private func activeCard(_ drive: DriveRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(drive.car.title, systemImage: "steeringwheel").font(.headline)
                Spacer()
                Text(drive.ended != nil ? "Ready to save" : tracker.recording ? "Recording" : "Paused")
                    .font(.caption.bold()).foregroundStyle(tracker.recording ? .red : Palette.muted)
            }
            if !drive.points.isEmpty {
                DriveRouteMap(drive: drive).frame(height: 165).clipShape(RoundedRectangle(cornerRadius: 11))
            } else {
                Text(tracker.recording ? "Waiting for a GPS fix" : "No GPS points recorded")
                    .font(.caption).foregroundStyle(Palette.muted)
            }
            HStack(spacing: 17) {
                Label("\(drive.travelled / 1000, specifier: "%.1f") km", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                Label("\(drive.topSpeed, specifier: "%.0f") km/h max", systemImage: "speedometer")
            }.font(.caption).foregroundStyle(Palette.muted)
            if drive.ended == nil {
                Toggle("Share live drive with family", isOn: Binding(
                    get: { tracker.sharingDriving }, set: { tracker.setDrivingShare($0) }
                ))
                .font(.subheadline)
                Text("Shares your driving status, moving map position, and GPS speed while recording.")
                    .font(.caption).foregroundStyle(Palette.muted)
                HStack {
                    Button(tracker.recording ? "Pause" : "Resume") {
                        if tracker.recording { tracker.pause() } else { tracker.resume() }
                    }.buttonStyle(.bordered)
                    Button("End drive") {
                        tracker.end()
                        editing = tracker.draft
                    }.buttonStyle(.borderedProminent)
                    Spacer()
                    Button("Cancel", role: .destructive) { confirmCancel = true }.buttonStyle(.borderless)
                }
            } else {
                HStack {
                    Button("Review and save") { editing = drive }.buttonStyle(.borderedProminent)
                    Button("Discard", role: .destructive) { confirmCancel = true }.buttonStyle(.borderless)
                }
            }
        }.padding(14).background(.white, in: RoundedRectangle(cornerRadius: 17))
    }

    private func load() async {
        defer { loading = false }
        do {
            records = try await store.driveHistory()
            loadError = nil
        } catch {
            loadError = "Drive history is temporarily unavailable."
        }
    }
}

private struct DriveStartScreen: View {
    let car: FamilyCar
    @ObservedObject var tracker: JourneyTracker
    @Environment(\.dismiss) private var dismiss
    @State private var odometer = ""
    @State private var fuel = ""
    @State private var shareDrive = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DriveReadingField(label: "Start odometer (km)", value: $odometer)
                    DriveReadingField(label: "Start fuel (%)", value: $fuel)
                } header: { Text(car.year + " " + car.title) }
                  footer: { Text("Both readings are optional. Enter them while parked.") }
                Section {
                    Toggle("Share live drive with family", isOn: $shareDrive)
                } footer: { Text("Your family can follow your live position and GPS speed while the drive is recording. You can stop sharing during the drive.") }
            }
            .navigationTitle("Before you drive")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start") {
                        tracker.start(car: car, odometer: reading(odometer), fuel: percentage(fuel), shareDrive: shareDrive)
                        if tracker.draft != nil { dismiss() }
                    }
                    .disabled(!validReading(odometer) || !validFuel(fuel))
                }
            }
        }
    }
}

private struct DriveEditor: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    let isDraft: Bool
    let save: (DriveRecord) async throws -> Void
    @State private var drive: DriveRecord
    @State private var start: String
    @State private var end: String
    @State private var fuelStart: String
    @State private var fuelEnd: String
    @State private var saving = false
    @State private var speedLimit: String
    @State private var shareMode: DriveShareMode?

    private enum DriveShareMode: String, Identifiable {
        case report, arrived

        var id: String { rawValue }
        var title: String { self == .report ? "Share driving stats" : "Share arrival" }
    }

    private var limit: Int? {
        guard let value = Int(speedLimit), (1...200).contains(value) else { return nil }
        return value
    }

    private var validLimit: Bool { speedLimit.isEmpty || limit != nil }

    private var report: [(label: String, value: String)] {
        let summary = DriveSpeedReport(points: drive.points, limit: limit)
        return [
            ("Average GPS speed", summary.average.map { $0.formatted(.number.precision(.fractionLength(1))) + " km/h" } ?? "Unavailable"),
            ("Hard braking events", summary.hardBraking.map(String.init) ?? "Unavailable"),
            (limit.map { "Events over \($0) km/h" } ?? "Overspeed events",
             limit == nil ? "Set a threshold" : summary.overspeed.map(String.init) ?? "Unavailable")
        ]
    }

    private var shareText: String {
        let distance = (drive.travelled / 1000).formatted(.number.precision(.fractionLength(1)))
        let heading = "Drive report · \(drive.car.year) \(drive.car.title)"
        return ([heading, "GPS distance: \(distance) km"] +
                report.map { "\($0.label): \($0.value)" } +
                ["GPS estimates. Overspeed uses the selected threshold."]).joined(separator: "\n")
    }

    init(drive: DriveRecord, isDraft: Bool, save: @escaping (DriveRecord) async throws -> Void) {
        self.isDraft = isDraft
        self.save = save
        _drive = State(initialValue: drive)
        _start = State(initialValue: drive.startOdometer.map { $0.formatted(.number.grouping(.never)) } ?? "")
        _end = State(initialValue: drive.endOdometer.map { $0.formatted(.number.grouping(.never)) } ?? "")
        _fuelStart = State(initialValue: drive.startFuel.map(String.init) ?? "")
        _fuelEnd = State(initialValue: drive.endFuel.map(String.init) ?? "")
        _speedLimit = State(initialValue: drive.reportSpeedLimit.map(String.init) ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("GPS route") {
                    if drive.points.isEmpty { Text("No GPS points were recorded.") }
                    else { DriveRouteMap(drive: drive).frame(height: 210) }
                    LabeledContent("GPS distance") { Text("\(drive.travelled / 1000, specifier: "%.1f") km") }
                    LabeledContent("Top GPS speed") { Text("\(drive.topSpeed, specifier: "%.0f") km/h") }
                    LabeledContent("Recorded time", value: Duration.seconds(drive.elapsed).formatted(.time(pattern: .hourMinuteSecond)))
                }
                Section {
                    ForEach(report, id: \.label) { metric in
                        LabeledContent(metric.label, value: metric.value)
                    }
                    DriveReadingField(label: "Overspeed threshold (km/h)", value: $speedLimit)
                    Button("Share stats in chat", systemImage: "paperplane") { shareMode = .report }
                        .disabled(!validLimit || saving)
                } header: {
                    Text("Driving stats")
                } footer: {
                    Text(validLimit
                         ? "GPS estimates. Hard braking means slowing by at least 3 m/s each second. Set a threshold from 1 to 200 km/h to count overspeed events."
                         : "Enter a threshold from 1 to 200 km/h, or leave it blank.")
                }
                if drive.points.contains(where: { $0.speed != nil }) {
                    Section("Speed over time") {
                        let stride = max(1, drive.points.count / 250)
                        Chart {
                            ForEach(drive.points.indices.filter { $0.isMultiple(of: stride) || $0 == drive.points.count - 1 },
                                    id: \.self) { index in
                                let point = drive.points[index]
                                if let speed = point.speed {
                                    LineMark(x: .value("Time", point.time), y: .value("Speed (km/h)", speed),
                                             series: .value("Segment", point.segment))
                                        .foregroundStyle(Palette.blue)
                                }
                            }
                        }
                        .chartYAxisLabel("km/h")
                        .frame(height: 125)
                        .accessibilityLabel("Recorded speed in kilometres per hour")
                    }
                }
                if drive.ended != nil {
                    Section("Arrival") {
                        Button("I’ve arrived", systemImage: "checkmark.circle") { shareMode = .arrived }
                            .disabled(saving)
                    }
                }
                Section {
                    Picker("Vehicle", selection: $drive.car) {
                        ForEach(FamilyCar.allCases) { Text($0.year + " " + $0.title).tag($0) }
                    }
                    DriveReadingField(label: "Start odometer (km)", value: $start)
                    DriveReadingField(label: "End odometer (km)", value: $end)
                    DriveReadingField(label: "Start fuel (%)", value: $fuelStart)
                    DriveReadingField(label: "End fuel (%)", value: $fuelEnd)
                    TextField("Notes", text: $drive.notes, axis: .vertical).lineLimit(2...5)
                } header: {
                    Text("Trip readings")
                } footer: {
                    if let first = reading(start), let last = reading(end), last < first {
                        Text("End odometer must be at least the start reading.")
                    } else {
                        Text("Readings are optional and entered manually.")
                    }
                }
            }
            .navigationTitle(isDraft ? "Save drive" : "Drive details")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") {
                        saving = true
                        drive.startOdometer = reading(start)
                        drive.endOdometer = reading(end)
                        drive.startFuel = percentage(fuelStart)
                        drive.endFuel = percentage(fuelEnd)
                        drive.reportSpeedLimit = limit
                        store.perform {
                            defer { saving = false }
                            try await save(drive)
                            dismiss()
                        }
                    }.disabled(saving || !valid)
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .sheet(item: $shareMode) { mode in
            DriveReportShare(title: mode.title, text: mode == .report ? shareText : "I’ve arrived safely. ✅")
        }
    }

    private var valid: Bool {
        guard validReading(start), validReading(end), validFuel(fuelStart), validFuel(fuelEnd),
              drive.notes.count <= 500, validLimit else { return false }
        if let initial = reading(start), let final = reading(end) { return final >= initial }
        return true
    }
}

private struct DriveReportShare: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    let title: String
    let text: String
    @State private var sending = false
    @State private var failure: String?
    @State private var chat: Conversation?
    @State private var recipient: Member?

    var body: some View {
        NavigationStack {
            List {
                Section("Message preview") { Text(text).font(.footnote) }
                if !store.chats.isEmpty {
                    Section("Chats") {
                        ForEach(store.chats) { option in
                            destination(store.title(option), selected: chat?.id == option.id) {
                                chat = option
                                recipient = nil
                            }
                        }
                    }
                }
                Section("People") {
                    ForEach(store.users.filter { $0.id != store.user?.id && $0.key != nil }) { member in
                        destination(member.name, selected: recipient?.id == member.id) {
                            recipient = member
                            chat = nil
                        }
                    }
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .disabled(sending)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "Sending…" : "Send") { send() }
                        .disabled(sending || (chat == nil && recipient == nil))
                }
            }
        }.interactiveDismissDisabled(sending)
    }

    private func destination(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(name).foregroundStyle(Palette.ink)
                Spacer()
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.blue) }
            }.contentShape(Rectangle())
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func send() {
        sending = true
        failure = nil
        Task {
            defer { sending = false }
            do {
                let target: Conversation
                if let chat { target = chat }
                else if let recipient { target = try await store.findOrCreateConversation([recipient.id]) }
                else { return }
                try await store.send(Payload(type: "text", value: text), to: target, refreshHistory: false)
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

private struct DriveReadingField: View {
    let label: String
    @Binding var value: String

    var body: some View {
        LabeledContent(label) {
            TextField("Optional", text: $value)
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .accessibilityLabel(label)
        }
    }
}

private func reading(_ value: String) -> Double? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalized = trimmed.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
    guard let number = Double(normalized), number.isFinite, (0...10_000_000).contains(number) else { return nil }
    return number
}

private func percentage(_ value: String) -> Int? {
    guard let number = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)), (0...100).contains(number) else { return nil }
    return number
}

private func validReading(_ value: String) -> Bool {
    value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || reading(value) != nil
}

private func validFuel(_ value: String) -> Bool {
    value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || percentage(value) != nil
}

private struct DriveRouteMap: View {
    let drive: DriveRecord
    @State private var position: MapCameraPosition = .automatic

    var body: some View {
        Map(position: $position) {
            ForEach(Array(drive.segments.enumerated()), id: \.offset) { _, coordinates in
                if coordinates.count > 1 {
                    MapPolyline(coordinates: coordinates).stroke(Palette.blue, lineWidth: 4)
                }
            }
            if let first = drive.points.first { Marker("Start", systemImage: "play.fill", coordinate: first.coordinate).tint(.green) }
            if let last = drive.points.last, drive.points.count > 1 {
                Marker(drive.ended == nil ? "Latest" : "End", systemImage: "flag.fill", coordinate: last.coordinate)
                    .tint(Palette.blue)
            }
        }.onChange(of: drive.points.count, initial: true) { _, _ in
            if let rect = mapBounds(drive.points.map(\.coordinate)) { position = .rect(rect) }
        }
    }
}

private func mapBounds(_ coordinates: [CLLocationCoordinate2D]) -> MKMapRect? {
    guard !coordinates.isEmpty else { return nil }
    let rect = coordinates.reduce(MKMapRect.null) { bounds, coordinate in
        let point = MKMapPoint(coordinate)
        return bounds.union(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
    }
    return rect.insetBy(dx: -max(rect.width * 0.20, 900), dy: -max(rect.height * 0.20, 900))
}
