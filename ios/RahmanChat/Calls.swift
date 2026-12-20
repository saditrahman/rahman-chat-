import AVFoundation
import SwiftUI
import WebRTC

struct CallRoom: Identifiable {
    let id: String
    let chat: Conversation
    let title: String
    let selfID: String
    let inviter: String
    let video: Bool
}

@MainActor
final class CallController: NSObject, ObservableObject {
    @Published private(set) var active: CallRoom?
    @Published private(set) var incoming: CallRoom?
    @Published private(set) var videos: [String: RTCVideoTrack] = [:]
    @Published private(set) var muted = false
    @Published private(set) var cameraOff = false
    @Published private(set) var connecting = false
    @Published private(set) var status = "Connecting…"
    @Published var soundsEnabled = true {
        didSet { updateTone() }
    }

    var send: ((CallRoom, String, String, SignalData) async throws -> Void)?
    var ice: (() async throws -> [IceServer])?
    var displayName: ((String) -> String)?
    var onError: ((Error) -> Void)?
    var log: ((Conversation, Payload) async throws -> Void)?

    private lazy var factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),
            decoderFactory: RTCDefaultVideoDecoderFactory()
        )
    }()

    private var camera: RTCCameraVideoCapturer?
    private var cameraInput: (AVCaptureDevice, AVCaptureDevice.Format)?
    private var source: RTCVideoSource?
    private var localVideo: RTCVideoTrack?
    private var localAudio: RTCAudioTrack?
    private var peers: [String: RTCPeerConnection] = [:]
    private var pendingICE: [String: [RTCIceCandidate]] = [:]
    private var offered: Set<String> = []
    private var seen: Set<String> = []
    private var ringing: Task<Void, Never>?
    private var dialing: Task<Void, Never>?
    private var connectedAt: Date?
    private var usedVideo = false
    private var backgrounded = false
    private var ringPeer = false
    private var tone: AVAudioPlayer?
    private var playingIncoming: Bool?
    private var config = RTCConfiguration()

    func start(chat: Conversation, title: String, selfID: String, video: Bool) async throws {
        let call = CallRoom(id: UUID().uuidString, chat: chat, title: title, selfID: selfID, inviter: selfID, video: video)
        try await begin(call, type: "invite")
    }

    func accept() async throws {
        guard let incoming else { return }
        try await begin(incoming, type: "join")
    }

    func decline() async throws {
        guard let incoming else { return }
        self.incoming = nil
        ringing?.cancel()
        updateTone()
        try await send?(incoming, incoming.inviter, "decline", SignalData())
    }

    private func begin(_ call: CallRoom, type: String) async throws {
        guard active == nil, !connecting else { return }
        connecting = true
        updateTone()
        defer { connecting = false; updateTone() }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw AppError("Allow microphone access in Settings to join a call.")
        }
        let servers = try await ice?() ?? []
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = servers.map { server in
            RTCIceServer(urlStrings: server.urls, username: server.username, credential: server.credential)
        }
        self.config = config
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.playAndRecord, mode: call.video ? .videoChat : .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try audioSession.setActive(true)
        localAudio = factory.audioTrack(with: factory.audioSource(with: nil), trackId: "audio")
        let source = factory.videoSource()
        self.source = source
        let video = factory.videoTrack(with: source, trackId: "video")
        localVideo = video
        videos[call.selfID] = video
        cameraOff = true
        video.isEnabled = false
        if call.video {
            do { try await enableCamera() }
            catch { onError?(error) }
        }
        usedVideo = !cameraOff
        status = "Connecting…"
        ringPeer = false
        incoming = nil
        ringing?.cancel()
        active = call
        updateTone()
        dialing?.cancel()
        dialing = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(65)) } catch { return }
            guard let self, self.active?.id == call.id, self.connectedAt == nil else { return }
            await self.finish(reason: "Unanswered")
        }
        var notified = false
        for id in call.chat.members where id != call.selfID {
            do {
                try await send?(call, id, type, SignalData(video: call.video))
                notified = true
            }
            catch { onError?(error) }
        }
        if !notified, active?.id == call.id { await finish(reason: "Failed") }
    }

    func finish(reason: String? = nil, notifyPeers: Bool = true) async {
        guard let call = active else { return }
        let duration = connectedAt.map { max(1, Int(Date().timeIntervalSince($0))) }
        let label = usedVideo || call.video ? "Video call" : "Audio call"
        let result = reason ?? (duration == nil ? "Cancelled" : "Ended")
        reset()
        if notifyPeers {
            for id in call.chat.members where id != call.selfID {
                try? await send?(call, id, "leave", SignalData())
            }
        }
        if call.selfID == call.inviter {
            do { try await log?(call.chat, Payload(type: "call", value: label, name: result, duration: duration)) }
            catch { onError?(error) }
        }
    }

    func reset() {
        let hadCall = active != nil
        active = nil
        incoming = nil
        ringing?.cancel()
        dialing?.cancel()
        connectedAt = nil
        ringPeer = false
        status = "Connecting…"
        usedVideo = false
        updateTone()
        camera?.stopCapture()
        camera = nil
        cameraInput = nil
        peers.values.forEach { $0.close() }
        peers.removeAll()
        videos.removeAll()
        pendingICE.removeAll()
        offered.removeAll()
        source = nil
        localVideo = nil
        localAudio = nil
        muted = false
        cameraOff = false
        if hadCall { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    func toggleMute() {
        muted.toggle()
        localAudio?.isEnabled = !muted
    }

    func toggleCamera() async throws {
        if cameraOff {
            guard let call = active else { return }
            try await enableCamera(expectedCall: call.id)
            usedVideo = true
        } else {
            cameraOff = true
            localVideo?.isEnabled = false
            if !backgrounded { await camera?.stopCapture() }
        }
    }

    func setBackgrounded(_ backgrounded: Bool) {
        guard self.backgrounded != backgrounded else { return }
        self.backgrounded = backgrounded
        if !cameraOff, let camera, let (device, format) = cameraInput {
            if backgrounded {
                localVideo?.isEnabled = false
                camera.stopCapture()
            } else {
                startCamera(camera, device: device, format: format)
                localVideo?.isEnabled = true
            }
        }
        updateTone()
    }

    private func enableCamera(expectedCall: String? = nil) async throws {
        #if targetEnvironment(simulator)
        if expectedCall != nil { throw AppError("Video capture requires an iPhone or iPad.") }
        #else
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            throw AppError("Allow camera access in Settings to turn on video. Audio can continue.")
        }
        if let expectedCall, active?.id != expectedCall { return }
        guard let source else { return }
        if camera == nil {
            guard let device = RTCCameraVideoCapturer.captureDevices().first(where: { $0.position == .front })
                    ?? RTCCameraVideoCapturer.captureDevices().first,
                  let format = RTCCameraVideoCapturer.supportedFormats(for: device).min(by: {
                      abs(Int(CMVideoFormatDescriptionGetDimensions($0.formatDescription).width) - 640)
                          < abs(Int(CMVideoFormatDescriptionGetDimensions($1.formatDescription).width) - 640)
                  }) else { throw AppError("The camera is unavailable.") }
            camera = RTCCameraVideoCapturer(delegate: source)
            cameraInput = (device, format)
        }
        guard let camera, let (device, format) = cameraInput else { return }
        cameraOff = false
        if !backgrounded {
            startCamera(camera, device: device, format: format)
            localVideo?.isEnabled = true
        }
        #endif
    }

    private func updateTone() {
        let next: Bool? = if !backgrounded && soundsEnabled && incoming != nil && !connecting { true }
                          else if !backgrounded && soundsEnabled && ringPeer && connectedAt == nil { false }
                          else { nil }
        guard next != playingIncoming else { return }
        tone?.stop()
        tone = nil
        playingIncoming = next
        guard let next else { return }
        tone = try? AVAudioPlayer(data: Self.toneData(incoming: next))
        tone?.volume = 0.22
        tone?.numberOfLoops = -1
        tone?.play()
    }

    private static func toneData(incoming: Bool) -> Data {
        let rate = 8000
        let duration = incoming ? 2.0 : 3.0
        let count = Int(Double(rate) * duration)
        var data = Data()
        func write<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        write(UInt32(36 + 2 * count))
        data.append(contentsOf: "WAVEfmt ".utf8)
        write(UInt32(16))
        write(UInt16(1))
        write(UInt16(1))
        write(UInt32(rate))
        write(UInt32(rate * 2))
        write(UInt16(2))
        write(UInt16(16))
        data.append(contentsOf: "data".utf8)
        write(UInt32(2 * count))
        for sample in 0..<count {
            let time = Double(sample) / Double(rate)
            let offset = incoming && time >= 0.30 ? time - 0.30 : time
            let length = incoming ? 0.19 : 0.65
            let envelope = max(0, min(1, offset * 100, (length - offset) * 55))
            let frequency = incoming ? (time >= 0.30 ? 659.25 : 523.25) : 440.0
            write(Int16((sin(2 * .pi * frequency * time) + sin(2 * .pi * 1.2 * frequency * time)) * envelope * 3500))
        }
        return data
    }

    private func startCamera(_ camera: RTCCameraVideoCapturer, device: AVCaptureDevice, format: AVCaptureDevice.Format) {
        let maxFPS = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 20
        camera.startCapture(with: device, format: format, fps: max(1, min(24, Int(maxFPS))))
    }

    func receive(_ signal: Signal, data: SignalData, chat: Conversation, title: String, selfID: String) async {
        guard seen.insert(signal.id).inserted else { return }
        if seen.count > 1200 { seen = [signal.id] }
        if signal.type == "invite", active == nil, incoming == nil {
            incoming = CallRoom(id: signal.call, chat: chat, title: title, selfID: selfID, inviter: signal.from, video: data.video ?? true)
            ringing?.cancel()
            ringing = Task { [weak self] in
                try? await Task.sleep(for: .seconds(80))
                guard !Task.isCancelled, self?.incoming?.id == signal.call else { return }
                self?.incoming = nil
                self?.updateTone()
            }
            updateTone()
            if let incoming { try? await send?(incoming, signal.from, "ringing", SignalData()) }
            return
        }
        guard let call = active, signal.call == call.id else {
            if signal.type == "leave", incoming?.id == signal.call, incoming?.inviter == signal.from {
                incoming = nil
                ringing?.cancel()
                updateTone()
            }
            return
        }
        let from = signal.from
        do {
            switch signal.type {
            case "ringing":
                if call.selfID == call.inviter, connectedAt == nil, peers.isEmpty {
                    status = "Ringing…"
                    ringPeer = true
                    updateTone()
                }
            case "join":
                if connectedAt == nil { status = "Connecting…"; ringPeer = false; updateTone() }
                if selfID < from { try await offer(call, to: from) }
                else { try await send?(call, from, "ready", SignalData()) }
            case "ready":
                if selfID < from { try await offer(call, to: from) }
            case "offer", "answer":
                guard let sdp = data.sdp else { return }
                let peer = try peer(from)
                let kind: RTCSdpType = signal.type == "offer" ? .offer : .answer
                try await peer.setRemoteDescription(RTCSessionDescription(type: kind, sdp: sdp))
                for candidate in pendingICE.removeValue(forKey: from) ?? [] { try? await peer.add(candidate) }
                if kind == .offer {
                    let answer = try await answer(peer)
                    try await peer.setLocalDescription(answer)
                    try await send?(call, from, "answer", SignalData(sdp: answer.sdp))
                }
            case "ice":
                guard let candidate = data.candidate, let index = data.index else { return }
                let ice = RTCIceCandidate(sdp: candidate, sdpMLineIndex: index, sdpMid: data.mid)
                if let peer = peers[from], peer.remoteDescription != nil { try? await peer.add(ice) }
                else { pendingICE[from, default: []].append(ice) }
            case "leave", "decline":
                peers.removeValue(forKey: from)?.close()
                videos.removeValue(forKey: from)
                offered.remove(from)
                pendingICE.removeValue(forKey: from)
                if call.chat.members.count == 2 {
                    await finish(reason: signal.type == "decline" ? "Declined" : nil, notifyPeers: false)
                }
            default: break
            }
        } catch { onError?(error) }
    }

    private func offer(_ call: CallRoom, to id: String) async throws {
        guard offered.insert(id).inserted else { return }
        do {
            let peer = try peer(id)
            let description = try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<RTCSessionDescription, Error>) in
                peer.offer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)) {
                    description, error in
                    if let description { continuation.resume(returning: description) }
                    else { continuation.resume(throwing: error ?? AppError("Could not start the call.")) }
                }
            }
            try await peer.setLocalDescription(description)
            try await send?(call, id, "offer", SignalData(sdp: description.sdp))
        } catch {
            offered.remove(id)
            throw error
        }
    }

    private func answer(_ peer: RTCPeerConnection) async throws -> RTCSessionDescription {
        try await withCheckedThrowingContinuation { continuation in
            peer.answer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)) {
                description, error in
                if let description { continuation.resume(returning: description) }
                else { continuation.resume(throwing: error ?? AppError("Could not answer the call.")) }
            }
        }
    }

    private func peer(_ id: String) throws -> RTCPeerConnection {
        if let peer = peers[id] { return peer }
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let peer = factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            throw AppError("Could not create a video connection.")
        }
        if let localAudio { _ = peer.add(localAudio, streamIds: ["rahman"]) }
        if let localVideo { _ = peer.add(localVideo, streamIds: ["rahman"]) }
        peers[id] = peer
        return peer
    }
}

extension CallController: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        Task { @MainActor in
            guard self.peers.values.contains(where: { $0 === peerConnection }) else { return }
            if newState == .connected || newState == .completed {
                if self.connectedAt == nil { self.connectedAt = Date() }
                self.status = "Connected"
                self.ringPeer = false
                self.dialing?.cancel()
                self.updateTone()
            } else if newState == .failed {
                if self.connectedAt == nil, self.active?.chat.members.count == 2 {
                    await self.finish(reason: "Failed")
                }
                self.onError?(AppError("The call could not connect. Check your network or TURN settings."))
            }
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        Task { @MainActor in
            guard let call = self.active, let id = self.peers.first(where: { $0.value === peerConnection })?.key else { return }
            let data = SignalData(candidate: candidate.sdp, mid: candidate.sdpMid, index: candidate.sdpMLineIndex)
            do { try await self.send?(call, id, "ice", data) }
            catch { self.onError?(error) }
        }
    }

    nonisolated func peerConnection(
        _ peerConnection: RTCPeerConnection, didStartReceivingOn transceiver: RTCRtpTransceiver
    ) {
        Task { @MainActor in
            guard let id = self.peers.first(where: { $0.value === peerConnection })?.key,
                  let video = transceiver.receiver.track as? RTCVideoTrack else { return }
            self.videos[id] = video
        }
    }
}

struct VideoTile: UIViewRepresentable {
    let track: RTCVideoTrack

    final class Coordinator {
        var track: RTCVideoTrack?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView(frame: .zero)
        view.videoContentMode = .scaleAspectFill
        return view
    }

    func updateUIView(_ view: RTCMTLVideoView, context: Context) {
        guard context.coordinator.track !== track else { return }
        context.coordinator.track?.remove(view)
        track.add(view)
        context.coordinator.track = track
    }

    static func dismantleUIView(_ view: RTCMTLVideoView, coordinator: Coordinator) {
        coordinator.track?.remove(view)
    }
}
