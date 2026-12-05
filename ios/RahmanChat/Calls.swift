import AVFoundation
import SwiftUI
import WebRTC

struct CallRoom: Identifiable {
    let id: String
    let chat: Conversation
    let title: String
    let selfID: String
    let inviter: String
}

@MainActor
final class CallController: NSObject, ObservableObject {
    @Published private(set) var active: CallRoom?
    @Published private(set) var incoming: CallRoom?
    @Published private(set) var videos: [String: RTCVideoTrack] = [:]
    @Published private(set) var muted = false
    @Published private(set) var cameraOff = false
    @Published private(set) var connecting = false

    var send: ((CallRoom, String, String, SignalData) async throws -> Void)?
    var ice: (() async throws -> [IceServer])?
    var displayName: ((String) -> String)?
    var onError: ((Error) -> Void)?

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
    private var config = RTCConfiguration()

    func start(chat: Conversation, title: String, selfID: String) async throws {
        let call = CallRoom(id: UUID().uuidString, chat: chat, title: title, selfID: selfID, inviter: selfID)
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
        try await send?(incoming, incoming.inviter, "decline", SignalData())
    }

    private func begin(_ call: CallRoom, type: String) async throws {
        guard active == nil, !connecting else { return }
        connecting = true
        defer { connecting = false }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw AppError("Allow microphone access in Settings to join a call.")
        }
        #if !targetEnvironment(simulator)
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            throw AppError("Allow camera access in Settings to start video.")
        }
        #endif
        let servers = try await ice?() ?? []
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = servers.map { server in
            RTCIceServer(urlStrings: server.urls, username: server.username, credential: server.credential)
        }
        self.config = config
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.playAndRecord, mode: .videoChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try audioSession.setActive(true)
        localAudio = factory.audioTrack(with: factory.audioSource(with: nil), trackId: "audio")
        let source = factory.videoSource()
        self.source = source
        let video = factory.videoTrack(with: source, trackId: "video")
        localVideo = video
        videos[call.selfID] = video
        #if targetEnvironment(simulator)
        cameraOff = true
        #else
        if let device = RTCCameraVideoCapturer.captureDevices().first(where: { $0.position == .front })
            ?? RTCCameraVideoCapturer.captureDevices().first,
           let format = RTCCameraVideoCapturer.supportedFormats(for: device).min(by: {
               abs(Int(CMVideoFormatDescriptionGetDimensions($0.formatDescription).width) - 640)
                   < abs(Int(CMVideoFormatDescriptionGetDimensions($1.formatDescription).width) - 640)
           }) {
            let capturer = RTCCameraVideoCapturer(delegate: source)
            camera = capturer
            cameraInput = (device, format)
            startCamera(capturer, device: device, format: format)
        } else {
            cameraOff = true
        }
        #endif
        incoming = nil
        ringing?.cancel()
        active = call
        for id in call.chat.members where id != call.selfID {
            do { try await send?(call, id, type, SignalData()) }
            catch { onError?(error) }
        }
    }

    func finish() async {
        guard let call = active else { return }
        reset()
        for id in call.chat.members where id != call.selfID {
            try? await send?(call, id, "leave", SignalData())
        }
    }

    func reset() {
        let hadCall = active != nil
        active = nil
        incoming = nil
        ringing?.cancel()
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

    func toggleCamera() {
        guard let camera, let (device, format) = cameraInput else { return }
        cameraOff.toggle()
        localVideo?.isEnabled = !cameraOff
        if cameraOff { camera.stopCapture() }
        else { startCamera(camera, device: device, format: format) }
    }

    private func startCamera(_ camera: RTCCameraVideoCapturer, device: AVCaptureDevice, format: AVCaptureDevice.Format) {
        let maxFPS = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 20
        camera.startCapture(with: device, format: format, fps: max(1, min(24, Int(maxFPS))))
    }

    func receive(_ signal: Signal, data: SignalData, chat: Conversation, title: String, selfID: String) async {
        guard seen.insert(signal.id).inserted else { return }
        if seen.count > 1200 { seen = [signal.id] }
        if signal.type == "invite", active == nil, incoming == nil {
            incoming = CallRoom(id: signal.call, chat: chat, title: title, selfID: selfID, inviter: signal.from)
            ringing?.cancel()
            ringing = Task { [weak self] in
                try? await Task.sleep(for: .seconds(80))
                guard !Task.isCancelled, self?.incoming?.id == signal.call else { return }
                self?.incoming = nil
            }
            return
        }
        guard let call = active, signal.call == call.id else {
            if signal.type == "leave", incoming?.id == signal.call, incoming?.inviter == signal.from {
                incoming = nil
                ringing?.cancel()
            }
            return
        }
        let from = signal.from
        do {
            switch signal.type {
            case "join":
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
                if call.chat.members.count == 2 { reset() }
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
        if newState == .failed {
            Task { @MainActor in self.onError?(AppError("The call could not connect. Check your network or TURN settings.")) }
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
