import Charts
import MapKit
import SceneKit
import SwiftUI

struct FamilyMapScreen: View {
    @EnvironmentObject private var store: ChatStore
    @ObservedObject var tracker: JourneyTracker
    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition = .automatic
    @State private var initialFit = false
    @State private var confirmShare = false

    private var members: [Member] { store.users.filter { $0.key != nil } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Map(position: $camera) {
                    ForEach(members) { member in
                        if let point = store.family[member.id]?.point {
                            Annotation(member.name, coordinate: point.coordinate) {
                                MemberAvatar(member: member, size: 32)
                                    .padding(3).background(.background, in: Circle())
                            }
                        }
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if !store.family.values.compactMap(\.point).isEmpty {
                        Button { fit() } label: { Image(systemName: "scope").padding(11) }
                            .buttonStyle(.borderedProminent).padding(12)
                            .accessibilityLabel("Fit shared locations")
                    }
                }
                .overlay(alignment: .center) {
                    if store.family.values.compactMap(\.point).isEmpty {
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
                                    Label("Driving", systemImage: "steeringwheel").foregroundStyle(Palette.blue)
                                } else if position?.point != nil {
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
        .onChange(of: store.family) { _, _ in fitOnce() }
    }

    private func fitOnce() {
        guard !initialFit, !store.family.values.compactMap(\.point).isEmpty else { return }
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
            CarRender(car: car).id(car).frame(height: 172).accessibilityHidden(true)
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
    @State private var shareStatus = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DriveReadingField(label: "Start odometer (km)", value: $odometer)
                    DriveReadingField(label: "Start fuel (%)", value: $fuel)
                } header: { Text(car.year + " " + car.title) }
                  footer: { Text("Both readings are optional. Enter them while parked.") }
                Section {
                    Toggle("Share driving status with family", isOn: $shareStatus)
                } footer: { Text("This shares your driving status. To share your current position, turn on live location in Family Map.") }
            }
            .navigationTitle("Before you drive")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start") {
                        tracker.start(car: car, odometer: reading(odometer), fuel: percentage(fuel), shareStatus: shareStatus)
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

    init(drive: DriveRecord, isDraft: Bool, save: @escaping (DriveRecord) async throws -> Void) {
        self.isDraft = isDraft
        self.save = save
        _drive = State(initialValue: drive)
        _start = State(initialValue: drive.startOdometer.map { $0.formatted(.number.grouping(.never)) } ?? "")
        _end = State(initialValue: drive.endOdometer.map { $0.formatted(.number.grouping(.never)) } ?? "")
        _fuelStart = State(initialValue: drive.startFuel.map(String.init) ?? "")
        _fuelEnd = State(initialValue: drive.endFuel.map(String.init) ?? "")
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
    }

    private var valid: Bool {
        guard validReading(start), validReading(end), validFuel(fuelStart), validFuel(fuelEnd),
              drive.notes.count <= 500 else { return false }
        if let initial = reading(start), let final = reading(end) { return final >= initial }
        return true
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

private struct CarRender: UIViewRepresentable {
    let car: FamilyCar

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = true
        view.scene = makeScene()
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {}

    private func makeScene() -> SCNScene {
        let scene = SCNScene()
        let root = scene.rootNode
        let suv = car == .d90
        let paint = suv ? UIColor(red: 0.18, green: 0.34, blue: 0.55, alpha: 1)
                        : UIColor(red: 0.69, green: 0.76, blue: 0.83, alpha: 1)
        let dark = UIColor(red: 0.09, green: 0.14, blue: 0.20, alpha: 1)
        func mesh(_ geometry: SCNGeometry, _ color: UIColor, _ x: Float, _ y: Float, _ z: Float) -> SCNNode {
            geometry.firstMaterial?.diffuse.contents = color
            let node = SCNNode(geometry: geometry)
            node.position = SCNVector3(x,y,z)
            root.addChildNode(node)
            return node
        }
        func profile(_ points: [CGPoint], depth: CGFloat, color: UIColor, z: Float) {
            let path = UIBezierPath()
            if let first = points.first { path.move(to: first) }
            for point in points.dropFirst() { path.addLine(to: point) }
            path.close()
            let shape = SCNShape(path: path, extrusionDepth: depth)
            shape.chamferRadius = depth > 0.1 ? 0.04 : 0
            _ = mesh(shape, color, 0, 0, z)
        }
        let top: CGFloat = suv ? 1.52 : 1.27
        let belt: CGFloat = suv ? 0.99 : 0.87
        let hood: CGFloat = suv ? 0.94 : 0.78
        profile([.init(x:-2.08,y:0.40), .init(x:2.12,y:0.40), .init(x:2.27,y:0.58),
                 .init(x:2.16,y:hood), .init(x:0.94,y:belt), .init(x:0.48,y:top),
                 .init(x:suv ? -1.59 : -1.42,y:top), .init(x:-2.02,y:belt)],
                depth: suv ? 1.7 : 1.55, color: paint, z:0)
        for side: Float in [-1,1] {
            let glass = side * (suv ? 0.858 : 0.783)
            profile([.init(x:-1.86,y:belt+0.05), .init(x:0.80,y:belt+0.05),
                     .init(x:0.40,y:top-0.08), .init(x:suv ? -1.54 : -1.36,y:top-0.08)],
                    depth:0.01,color:dark,z:glass)
            for x: Float in [-1.39,1.36] {
                let wheel = mesh(SCNCylinder(radius:suv ? 0.40 : 0.34,height:0.25), .black, x,0.39,side * 0.80)
                wheel.eulerAngles.x = .pi / 2
                let hub = mesh(SCNCylinder(radius:0.21,height:0.035), .lightGray,x,0.39,side * 0.94)
                hub.eulerAngles.x = .pi / 2
            }
            _ = mesh(SCNBox(width:0.13,height:0.09,length:0.31,chamferRadius:0.02),.white,2.15,Float(hood-0.07),side * 0.60)
            _ = mesh(SCNBox(width:0.08,height:0.13,length:0.26,chamferRadius:0.02),.systemRed,-2.04,Float(belt-0.13),side * 0.62)
        }
        _ = mesh(SCNBox(width:0.1,height:suv ? 0.25 : 0.17,length:0.91,chamferRadius:0.03),dark,2.19,0.66,0)
        let aim = SCNNode()
        aim.position = SCNVector3(0,0.72,0)
        root.addChildNode(aim)
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 5.0
        camera.position = SCNVector3(5.8,3.5,7.5)
        camera.constraints = [SCNLookAtConstraint(target: aim)]
        root.addChildNode(camera)
        for (kind, intensity, position): (SCNLight.LightType, CGFloat, SCNVector3) in [
            (.ambient, 600, .init(0,0,0)), (.omni, 950, .init(3,6,4))
        ] {
            let light = SCNNode()
            light.light = SCNLight()
            light.light?.type = kind
            light.light?.intensity = intensity
            light.position = position
            root.addChildNode(light)
        }
        return scene
    }
}
