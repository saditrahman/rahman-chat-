import CoreLocation
import CryptoKit
import Foundation
import SwiftUI

enum FamilyCar: String, CaseIterable, Codable, Identifiable {
    case d90, corolla

    var id: String { rawValue }
    var title: String { self == .d90 ? "LDV D90" : "Toyota Corolla Touring" }
    var year: String { self == .d90 ? "2025" : "2022" }
}

struct RoutePoint: Codable, Equatable {
    let latitude: Double
    let longitude: Double
    let time: Date
    let speed: Double?
    let segment: Int

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var location: CLLocation { .init(latitude: latitude, longitude: longitude) }

    init(_ fix: CLLocation, segment: Int = 0) {
        latitude = fix.coordinate.latitude
        longitude = fix.coordinate.longitude
        time = fix.timestamp
        speed = fix.speed >= 0 && fix.speed * 3.6 <= 300 ? fix.speed * 3.6 : nil
        self.segment = segment
    }
}

struct LiveMapPoint: Codable, Equatable {
    let latitude: Double
    let longitude: Double
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    init(_ point: RoutePoint) {
        latitude = point.latitude
        longitude = point.longitude
    }
}

struct FamilyPosition: Codable, Equatable {
    let driving: Bool
    let point: LiveMapPoint?
    let updated: Date
    var fixTime: Date? = nil
    var speedKPH: Double? = nil

    static func snapshot(driving: Bool, sharingLocation: Bool, activeSince: Date?,
                         latestFix: RoutePoint?, now: Date) -> FamilyPosition? {
        let fix = latestFix.flatMap { fix in abs(fix.time.timeIntervalSince(now)) <= 20 ? fix : nil }
        let driveFix = fix.flatMap { fix -> RoutePoint? in
            guard driving, let activeSince, fix.time >= activeSince.addingTimeInterval(-1) else { return nil }
            return fix
        }
        let sharedFix = sharingLocation ? fix : driveFix
        guard driving || sharedFix != nil else { return nil }
        return FamilyPosition(driving: driving, point: sharedFix.map(LiveMapPoint.init), updated: now,
                              fixTime: sharedFix?.time, speedKPH: driveFix?.speed)
    }

    var livePoint: LiveMapPoint? {
        guard let fixTime else { return point }
        return abs(fixTime.timeIntervalSinceNow) <= 20 ? point : nil
    }

    var drivingLabel: String {
        guard driving, livePoint != nil, let speedKPH, (0...300).contains(speedKPH) else { return "Driving" }
        return "Driving · " + speedKPH.formatted(.number.precision(.fractionLength(0))) + " km/h"
    }
}

struct FamilyEnvelope: Codable {
    let _id: String
    let box: Envelope
}

struct DriveRecord: Codable, Identifiable, Equatable {
    var id = UUID().uuidString.lowercased()
    var car: FamilyCar
    let started: Date
    var ended: Date?
    var points: [RoutePoint] = []
    var travelled = 0.0
    var topSpeed = 0.0
    var elapsed = 0.0
    var startOdometer: Double?
    var endOdometer: Double?
    var startFuel: Int?
    var endFuel: Int?
    var notes = ""
    var reportSpeedLimit: Int?

    var segments: [[CLLocationCoordinate2D]] {
        Dictionary(grouping: points, by: \.segment).sorted { $0.key < $1.key }
            .map { $0.value.map(\.coordinate) }
    }
}

struct DriveSpeedReport {
    let average: Double?
    let hardBraking: Int?
    let overspeed: Int?

    init(points: [RoutePoint], limit: Int?) {
        var seconds = 0.0
        var weightedSpeed = 0.0
        var brakingCount = 0
        var overspeedCount = 0
        var braking = false
        var aboveLimit = false
        var hasSpeed = false
        var previous: RoutePoint?

        for point in points {
            defer { previous = point }
            guard let speed = Self.validSpeed(point.speed) else {
                braking = false
                aboveLimit = false
                continue
            }
            hasSpeed = true
            let interval = previous.map { point.time.timeIntervalSince($0.time) } ?? 0
            if let previous, let prior = Self.validSpeed(previous.speed), previous.segment == point.segment,
               (0.5...8).contains(interval) {
                seconds += interval
                weightedSpeed += (prior + speed) / 2 * interval
                let isBraking = (prior - speed) / (3.6 * interval) >= 3
                if isBraking && !braking { brakingCount += 1 }
                braking = isBraking
            } else {
                braking = false
                aboveLimit = false
            }
            let exceeds = limit.map { speed > Double($0) } ?? false
            if exceeds && !aboveLimit { overspeedCount += 1 }
            aboveLimit = exceeds
        }

        average = seconds > 0 ? weightedSpeed / seconds : nil
        hardBraking = seconds > 0 ? brakingCount : nil
        overspeed = hasSpeed && limit != nil ? overspeedCount : nil
    }

    private static func validSpeed(_ speed: Double?) -> Double? {
        guard let speed, (0...300).contains(speed) else { return nil }
        return speed
    }
}

@MainActor
final class JourneyTracker: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var draft: DriveRecord?
    @Published private(set) var recording = false
    @Published private(set) var sharingLocation = false
    @Published private(set) var sharingDriving = false
    @Published private(set) var lastFix: RoutePoint?
    @Published private(set) var activeSince: Date?
    var publish: ((FamilyPosition?) async throws -> Void)?
    var onError: ((String) -> Void)?

    private let manager = CLLocationManager()
    private var file: URL?
    private var segment = 0
    private var checkpoint = Date.distantPast
    private var lastPublish = Date.distantPast
    private var queuedPublish: Task<Void, Never>?
    private var shareGeneration = UUID()

    override init() {
        super.init()
        manager.delegate = self
        manager.showsBackgroundLocationIndicator = true
        manager.pausesLocationUpdatesAutomatically = false
    }

    func setOwner(_ owner: String?, key: String?) {
        let identity = owner.flatMap { owner in key.map { owner + ":" + $0 } }
        let next = identity.map { id in
            let name = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
            return URL.applicationSupportDirectory.appending(path: "RahmanDrives/\(name).json")
        }
        guard next != file else { return }
        pause()
        shareGeneration = UUID()
        sharingLocation = false
        sharingDriving = false
        updateGPS()
        lastFix = nil
        lastPublish = .distantPast
        file = next
        draft = next.flatMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(DriveRecord.self, from: data)
        }
        segment = (draft?.points.last?.segment ?? -1) + 1
    }

    func setLiveLocation(_ enabled: Bool) {
        if enabled && !canRequestLocation() { return }
        sharingLocation = enabled
        updateGPS()
        queuePosition(force: true)
    }

    func stopSharingForLogout() async {
        pause()
        let hadSharing = sharingLocation || sharingDriving
        sharingLocation = false
        sharingDriving = false
        updateGPS()
        if hadSharing {
            queuePosition(force: true)
            await queuedPublish?.value
        }
    }

    func setDrivingShare(_ enabled: Bool) {
        guard let draft, draft.ended == nil, sharingDriving != enabled else { return }
        sharingDriving = enabled
        queuePosition(force: true)
    }

    func start(car: FamilyCar, odometer: Double?, fuel: Int?, shareDrive: Bool) {
        guard draft == nil, canRequestLocation() else { return }
        draft = DriveRecord(car: car, started: Date(), startOdometer: odometer, startFuel: fuel)
        segment = 0
        sharingDriving = shareDrive
        resume()
    }

    func resume() {
        guard draft?.ended == nil, draft != nil, !recording, canRequestLocation() else { return }
        activeSince = Date()
        recording = true
        saveCheckpoint()
        updateGPS()
        if authorized { queuePosition(force: true) }
    }

    func pause() {
        guard recording else { return }
        recording = false
        if let activeSince { draft?.elapsed += max(0, Date().timeIntervalSince(activeSince)) }
        activeSince = nil
        segment += 1
        saveCheckpoint()
        updateGPS()
        queuePosition(force: true)
    }

    func end() {
        guard draft?.ended == nil, draft != nil else { return }
        pause()
        draft?.ended = Date()
        sharingDriving = false
        saveCheckpoint()
    }

    func clearDraft() {
        pause()
        sharingDriving = false
        draft = nil
        if let file, FileManager.default.fileExists(atPath: file.path) {
            do { try FileManager.default.removeItem(at: file) }
            catch { onError?("The local drive draft could not be removed.") }
        }
    }

    func retain(_ drive: DriveRecord) {
        guard draft?.id == drive.id else { return }
        draft = drive
        saveCheckpoint()
    }

    private var authorized: Bool {
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
    }

    private func canRequestLocation() -> Bool {
        if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
            onError?("Allow location access in Settings to record a drive or share your live position.")
            return false
        }
        return true
    }

    private func updateGPS() {
        guard recording || sharingLocation else {
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = false
            return
        }
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
            return
        }
        guard authorized else { return }
        manager.activityType = recording ? .automotiveNavigation : .other
        manager.desiredAccuracy = recording ? kCLLocationAccuracyBest : kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = kCLDistanceFilterNone
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
    }

    private func queuePosition(force: Bool = false) {
        let running = recording && sharingDriving && authorized
        let publishInterval: TimeInterval = running ? 4 : 12
        guard force || Date().timeIntervalSince(lastPublish) >= publishInterval else { return }
        let now = Date()
        let position = FamilyPosition.snapshot(driving: running, sharingLocation: sharingLocation && authorized,
                                               activeSince: activeSince, latestFix: lastFix, now: now)
        if !force && position == nil { return }
        lastPublish = now
        let previous = queuedPublish
        let generation = UUID()
        shareGeneration = generation
        queuedPublish = Task { [weak self] in
            await previous?.value
            guard let self, generation == self.shareGeneration else { return }
            do { try await self.publish?(position) }
            catch { if force { self.onError?("Live status could not sync. Any previous share expires automatically.") } }
        }
    }

    private func record(_ fix: CLLocation) {
        guard fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= 65,
              abs(fix.timestamp.timeIntervalSinceNow) < 20,
              CLLocationCoordinate2DIsValid(fix.coordinate) else { return }
        let point = RoutePoint(fix, segment: segment)
        lastFix = point
        if recording, var drive = draft, let activeSince, fix.timestamp >= activeSince.addingTimeInterval(-1) {
            let last = drive.points.last
            if let value = point.speed, value <= 300 { drive.topSpeed = max(drive.topSpeed, value) }
            let shouldSample = last.map { $0.segment != segment || point.time.timeIntervalSince($0.time) >= 2 } ?? true
            if shouldSample {
                if let last, last.segment == segment {
                    let distance = point.location.distance(from: last.location)
                    let limit = point.time.timeIntervalSince(last.time) * 85 + fix.horizontalAccuracy
                    if distance <= limit { drive.travelled += distance }
                    else { segment += 1 }
                }
                if drive.points.count >= 10000 {
                    let prior = drive.points
                    drive.points = prior.enumerated().compactMap { index, item in
                        let previousSegment = index > 0 ? prior[index - 1].segment : nil
                        let nextSegment = index + 1 < prior.count ? prior[index + 1].segment : nil
                        return index.isMultiple(of: 2) || item.segment != previousSegment || item.segment != nextSegment ? item : nil
                    }
                    if drive.points.count >= 10000 {
                        drive.points = drive.points.enumerated().compactMap { index, item in
                            index.isMultiple(of: 2) || index == drive.points.count - 1 ? item : nil
                        }
                    }
                }
                drive.points.append(RoutePoint(fix, segment: segment))
            }
            draft = drive
            if Date().timeIntervalSince(checkpoint) >= 12 { saveCheckpoint() }
        }
        queuePosition()
    }

    private func saveCheckpoint() {
        guard let file, var draft else { return }
        if let activeSince { draft.elapsed += max(0, Date().timeIntervalSince(activeSince)) }
        do {
            var directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var properties = URLResourceValues()
            properties.isExcludedFromBackup = true
            try directory.setResourceValues(properties)
            try JSONEncoder().encode(draft).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            checkpoint = Date()
        } catch { onError?("The drive draft could not be saved on this iPhone.") }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if self.authorized {
                self.updateGPS()
                if self.recording || self.sharingLocation { self.queuePosition(force: true) }
            } else if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
                guard self.recording || self.sharingLocation else { return }
                self.sharingLocation = false
                self.pause()
                self.updateGPS()
                self.queuePosition(force: true)
                self.onError?("Location access is disabled. The route is paused.")
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard self.recording || self.sharingLocation else { return }
            for fix in locations { self.record(fix) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .locationUnknown { return }
        Task { @MainActor in self.onError?("GPS is temporarily unavailable. Check location access and try again.") }
    }
}
