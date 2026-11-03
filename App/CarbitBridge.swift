// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import Foundation
import Network
import UIKit
import PXCWire

/// Functional, foreground-only Carbit/EasyConn protocol probe.
/// Zontes 150X wire-level behavior is UNVERIFIED until an actual on-bike test.
final class CarbitBridge {
    var event: ((String) -> Void)?
    /// Content for the video stream; without it the built-in test card is sent.
    var dashState: DashState?
    /// True while the dash holds a PXC control/data link (called on the bridge queue).
    var onLink: ((Bool) -> Void)?
    private var linked = false
    private let queue = DispatchQueue(label: "ridescreen.network")
    private var listeners: [NWListener] = []
    private var connections: [ObjectIdentifier: Client] = [:]
    private var browser: NWBrowser?
    private var probeConnection: NWConnection?
    private var heartbeat: DispatchSourceTimer?
    private var sessionStatus: DispatchSourceTimer?
    private var rsa: RSACompatibility?
    private let uuid = UUID().uuidString
    private var channel = ""
    private var carData: NWConnection?
    private var carCtrl: NWConnection?
    private var encoder: H264TestEncoder?
    private var frames: [Data] = [] { didSet { queuedLock.withLock { queued = frames.count } } }
    private let queuedLock = NSLock()
    private var queued = 0
    private var waiters: [NWConnection] = []
    private var lastKeyframe: Data?
    /// After dropping frames the decoder needs a fresh keyframe; P-frames until then would
    /// smear the picture into blocks.
    private var awaitingKeyframe = false
    // How fast the dash really asks for frames (cmd 114), so we never encode more than it
    // takes. Written on `queue`, read by the encoder through the lock.
    private var requests = 0, sent = 0, dropped = 0
    private var countedAt = DispatchTime.now()
    private let rateLock = NSLock()
    private var rateCap = 30.0
    private var dashRate: Double { rateLock.withLock { rateCap } }
    private var lastFrameAt = DispatchTime.now()
    private var stallTimer: DispatchSourceTimer?
    private var retryTimer: DispatchSourceTimer?
    private var width = 800
    private var height = 384
    private var isRunning = false

    private final class Client {
        let connection: NWConnection
        let port: UInt16
        var pxc = PXCFrameStream()
        var media = MediaRequestStream()
        init(_ conn: NWConnection, port: UInt16) { connection = conn; self.port = port }
    }

    func start(manualBikeIP: String) {
        queue.async { [weak self] in self?.startInternal(manualBikeIP: manualBikeIP) }
    }
    func stop() { queue.async { [weak self] in self?.stopInternal() } }
    private func report(_ msg: String) { event?(msg) }

    private func startInternal(manualBikeIP: String) {
        stopInternal()
        isRunning = true
        do { rsa = try RSACompatibility() }
        catch { report("RSA setup failed: \(error)"); stopInternal(); return }

        for port: UInt16 in [10922, 10921, 10920] {
            do {
                guard let p = NWEndpoint.Port(rawValue: port) else { continue }
                let listener = try NWListener(using: .tcp, on: p)
                listener.stateUpdateHandler = { [weak self] state in
                    if case .ready = state { self?.report("Listening on TCP :\(port)") }
                    if case .failed(let err) = state { self?.report("Cannot listen :\(port): \(err)") }
                }
                listener.newConnectionHandler = { [weak self] conn in self?.accept(conn, port: port) }
                listeners.append(listener)
                listener.start(queue: queue)
            } catch {
                report("Port \(port) listener setup failed: \(error)")
                stopInternal(); return
            }
        }
        report("Listeners started. Keep the app foregrounded and the bike pairing screen open.")
        let host = manualBikeIP.trimmingCharacters(in: .whitespacesAndNewlines)
        // Probe AFTER creating listeners: the dash connects back immediately.
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.isRunning else { return }
            if host.isEmpty { self.browseEasyConn() }
            else if let port = NWEndpoint.Port(rawValue: 10930) {
                self.probe(.hostPort(host: NWEndpoint.Host(host), port: port))
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: .seconds(2))
        timer.setEventHandler { [weak self] in self?.sendHeartbeats() }
        timer.resume()
        heartbeat = timer
        let retry = DispatchSource.makeTimerSource(queue: queue)
        retry.schedule(deadline: .now() + 6, repeating: .seconds(5))
        retry.setEventHandler { [weak self] in self?.retryDiscovery(host: host) }
        retry.resume()
        retryTimer = retry
    }

    /// Auto-connect: keep looking for the dash until it connects back, e.g. after the bike is
    /// switched on and the iPhone rejoins its Wi-Fi, or after the link drops.
    private func retryDiscovery(host: String) {
        guard isRunning, carCtrl == nil, carData == nil, probeConnection == nil else { return }
        if host.isEmpty {
            browser?.cancel(); browser = nil
            browseEasyConn(quiet: true)
        } else if let port = NWEndpoint.Port(rawValue: 10930) {
            probe(.hostPort(host: NWEndpoint.Host(host), port: port))
        }
    }

    private func browseEasyConn(quiet: Bool = false) {
        if !quiet { report("Searching _EasyConn._tcp with Bonjour (or enter bike IP manually).") }
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: "_EasyConn._tcp", domain: nil), using: params)
        b.stateUpdateHandler = { [weak self] state in
            if case .failed(let err) = state { self?.report("Bonjour failed: \(err)") }
        }
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, self.isRunning, self.probeConnection == nil,
                  let found = results.first else { return }
            self.report("Discovered EasyConn; sending PXC probe.")
            self.probe(found.endpoint)
        }
        browser = b
        b.start(queue: queue)
    }

    private func probe(_ endpoint: NWEndpoint) {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .wifi
        let connection = NWConnection(to: endpoint, using: params)
        probeConnection = connection
        var parser = PXCFrameStream()
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                let payload = Data("{\"phoneType\":\"Android\",\"packageName\":\"com.cfmoto.cfmotointernational\"}".utf8)
                self.send(PXCFrame(BikeCommands.probe, payload), to: connection)
                self.report("Probe sent to EasyConn; awaiting acknowledgement.")
                self.receiveProbeAck(connection, parser: &parser)
            case .failed(let e):
                self.report("Probe failed: \(e)")
                connection.cancel()
                if self.probeConnection === connection { self.probeConnection = nil }
            case .waiting:
                // Dash not reachable (yet); drop it so the retry timer can try again.
                connection.cancel()
                if self.probeConnection === connection { self.probeConnection = nil }
            default: break
            }
        }
        connection.start(queue: queue)
    }

    // Avoid inout capture across escaping callbacks; each receive carries forward an owned parser.
    private func receiveProbeAck(_ connection: NWConnection, parser: inout PXCFrameStream) {
        let existing = parser
        receiveProbeAckLoop(connection, parser: existing)
    }
    private func receiveProbeAckLoop(_ connection: NWConnection, parser previous: PXCFrameStream) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            var parser = previous
            if let data { parser.append(data) }
            do {
                if let frame = try parser.next() {
                    let accepted = frame.command == BikeCommands.probeAck &&
                        String(data: frame.payload, encoding: .utf8)?.contains("true") == true
                    self.report(accepted ? "PROBE ACCEPTED — waiting for the dash to connect back" :
                                "Probe reply cmd=0x\(String(frame.command, radix: 16)): \(String(data: frame.payload, encoding: .utf8) ?? "")")
                    self.browser?.cancel(); self.browser = nil
                    connection.cancel()
                    if self.probeConnection === connection { self.probeConnection = nil }
                    return
                }
            } catch { self.report("Invalid probe response: \(error)"); connection.cancel(); return }
            if let error { self.report("Probe receive error: \(error)") }
            if !done && error == nil { self.receiveProbeAckLoop(connection, parser: parser) }
        }
    }

    private func accept(_ conn: NWConnection, port: UInt16) {
        let client = Client(conn, port: port)
        connections[ObjectIdentifier(conn)] = client
        conn.stateUpdateHandler = { [weak self, weak client] state in
            guard let self, let client else { return }
            switch state {
            case .ready:
                self.report("Bike connected on :\(port)")
                self.receive(client)
            case .failed(let err): self.report("Bike socket :\(port) failed: \(err)"); self.remove(client)
            case .cancelled: self.remove(client)
            default: break
            }
        }
        conn.start(queue: queue)
    }

    private func receive(_ client: Client) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak client] data, _, done, error in
            guard let self, let client else { return }
            if let data, !data.isEmpty {
                do {
                    if client.port == 10922 {
                        client.pxc.append(data)
                        while let frame = try client.pxc.next() { self.handlePXC(frame, on: client.connection) }
                    } else {
                        client.media.append(data)
                        while let req = try client.media.next() { self.handleMedia(req, on: client.connection) }
                    }
                } catch { self.report("Malformed :\(client.port) frame: \(error)"); client.connection.cancel(); return }
            }
            if let error { self.report("Socket :\(client.port) read error: \(error)") }
            if done || error != nil { self.remove(client); client.connection.cancel() }
            else { self.receive(client) }
        }
    }

    private func updateLink() {
        let now = carCtrl != nil || carData != nil
        guard now != linked else { return }
        linked = now
        onLink?(now)
    }

    private func handlePXC(_ frame: PXCFrame, on connection: NWConnection) {
        defer { updateLink() }
        let cmd = frame.command
        switch cmd {
        case BikeCommands.carCtrl:
            carCtrl = connection
            send(PXCFrame(cmd + 1), to: connection)
            report("CAR_CTRL selected")
        case BikeCommands.carData:
            carData = connection
            send(PXCFrame(cmd + 1), to: connection)
            report("CAR_DATA selected")
            startAppStatusTimer()
        case BikeCommands.clientInfo:
            guard let json = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any] else {
                report("Invalid CLIENT_INFO JSON"); return
            }
            channel = String(describing: json["channel"] ?? "")
            let huid = (json["HUID"] ?? json["huid"]) as? String ?? ""
            report("CLIENT_INFO channel=\(channel) HUName=\(json["HUName"] ?? "-")")
            var fields: [String: Any] = [
                "pxcVersion": "1.0.2", "phoneUUID": uuid,
                "phoneBrand": "Apple", "phoneModel": "iPhone",
                "phoneOsVersion": UIDevice.current.systemVersion, "phoneOs": "iOS",
                "package": "com.cfmoto.cfmotointernational", "versionCode": 126,
                "token": 0, "bluetoothName": "ScreenZT",
                "pubkey": rsa?.publicKeyBase64 ?? "", "encryptedHUID": "",
                "supportH264IFrame": true, "supportFunction": 0,
                "supportSyncCorrectTime": false,
                "appVersionFingerPrint": "ridescreen-ios-poc"
            ]
            if !huid.isEmpty {
                do { fields["encryptedHUID"] = try rsa?.signHUID(huid) ?? "" }
                catch { report("HUID signature failed: \(error)") }
            }
            send(PXCFrame(0x10011, jsonData(fields)), to: connection)
            report("CLIENT_INFO replied with ephemeral RSA key")
            if carData != nil { startAppStatusTimer() }
        case BikeCommands.querySpeed:
            send(PXCFrame(0x10691), to: connection)
        case BikeCommands.checkSN:
            send(PXCFrame(0x103e1), to: connection)
            let body = (try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any]) ?? [:]
            let serial = body["sn"] as? String ?? ""
            let result = jsonData(["isOk": true, "errCode": 0, "errMsg": "",
                                   "id": serial, "client_set": "easy_conn"])
            send(PXCFrame(BikeCommands.checkSNResult, result),
                 to: (channel == "21340" ? carData : nil) ?? connection)
            report("CHECK_SN accepted")
        case BikeCommands.heartbeat:
            send(PXCFrame(BikeCommands.heartbeatAck), to: connection)
        case BikeCommands.heartbeatAck, BikeCommands.checkSNResult + 1:
            break
        case BikeCommands.huTimeSync:
            // Echo known-good bike clock payload; do not overwrite dashboard time with empty data.
            if frame.payload.count >= 45 { send(PXCFrame(0x10601, frame.payload), to: connection) }
            else { send(PXCFrame(0x10601, clockPayload()), to: connection) }
        case BikeCommands.huQueryTime:
            // Clock sync for other variants requires further field verification.
            send(PXCFrame(0x10451, queryClockData()), to: connection)
        case 0x104a0, 0x103a0, 0x10020, 0x10780:
            send(PXCFrame(cmd + 1), to: connection)
        default:
            if cmd != 0x20021 && cmd != 0x201c1 && cmd != 0x10451 {
                report("Unhandled PXC command 0x\(String(cmd, radix: 16)) (\(frame.payload.count) bytes)")
            }
        }
    }

    private func clockPayload() -> Data {
        var out = [UInt8](repeating: 0, count: 45)
        out[0] = 0xfe; out[1] = 0xff; out[2] = 0xff; out[3] = 0xff
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let str = formatter.string(from: Date()) + "000000"
        for (index, byte) in str.utf8.prefix(29).enumerated() { out[16 + index] = byte }
        return Data(out)
    }
    private func queryClockData() -> Data {
        // Zontes Smart OEM clock JSON on channel 21340. Other dashes get
        // an empty reply until their clock format is verified on hardware.
        guard channel == "21340" else { return Data() }
        let now = Date()
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        let offsetMs = Int64(TimeZone.current.secondsFromGMT(for: now)) * 1000
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "dd.MM.yyyy HH:mm:ss"
        let dateTime = format.string(from: now) + String(format: ":%03d", ms % 1000)
        return jsonData(["time": ms, "currentTime": ms + offsetMs,
                         "currentTimeZone": TimeZone.current.identifier,
                         "dateTime": dateTime])
    }

    private func startAppStatusTimer() {
        sessionStatus?.cancel(); sessionStatus = nil
        guard channel == "21340" else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(150), repeating: .seconds(1))
        timer.setEventHandler { [weak self] in
            guard let self, let connection = self.carData else { return }
            let minSide = Int(min(UIScreen.main.nativeBounds.width, UIScreen.main.nativeBounds.height))
            let maxSide = Int(max(UIScreen.main.nativeBounds.width, UIScreen.main.nativeBounds.height))
            let body = self.jsonData(["displayRotation": 0, "width": minSide, "height": maxSide,
                                      "enableAccessibility": false, "enableAOAHid": true, "mode": 2])
            self.send(PXCFrame(BikeCommands.appStatusForeground, body), to: connection)
        }
        timer.resume(); sessionStatus = timer
    }

    private func sendHeartbeats() {
        guard isRunning else { return }
        if let ctrl = carCtrl { send(PXCFrame(BikeCommands.heartbeat), to: ctrl) }
        if let data = carData, data !== carCtrl { send(PXCFrame(BikeCommands.heartbeat), to: data) }
    }

    private func handleMedia(_ req: MediaRequest, on conn: NWConnection) {
        switch req.command {
        case 16:
            let b = [UInt8](req.body)
            let w = b.count >= 2 ? Int(ByteWire.u16(b, 0)) : 800
            let h = b.count >= 4 ? Int(ByteWire.u16(b, 2)) : 384
            width = max(64, min(w & ~15, 1920))
            height = max(64, min(h & ~15, 1088))
            let desiredEncoder = b.count >= 12 ? ByteWire.u32(b, 8) : 2
            let ext: UInt8 = b.count >= 30 ? b[29] : 0
            var reply = [UInt8]()
            ByteWire.append32(desiredEncoder == 0 ? 2 : desiredEncoder, to: &reply)
            ByteWire.append16(UInt16(width), to: &reply)
            ByteWire.append16(UInt16(height), to: &reply)
            reply.append(ext)
            send(MediaRequest(17, body: Data(reply)), to: conn)
            let size = CGSize(width: width, height: height)
            dashState?.update { $0.frameSize = size }
            report("Capture config \(width)x\(height)")
        case 48:
            var b = [UInt8]()
            ByteWire.append32(3, to: &b); ByteWire.append32(1, to: &b)
            send(MediaRequest(49, body: Data(b)), to: conn)
        case 64: send(MediaRequest(65), to: conn)
        case 96: send(MediaRequest(97, body: Data("{\"state\":0}".utf8)), to: conn)
        case 128: send(MediaRequest(129), to: conn)
        case 112:
            if encoder == nil {
                let source = H264TestEncoder()
                source.onAccessUnit = { [weak self] frame in
                    self?.queue.async { [weak self] in self?.gotEncodedFrame(frame) }
                }
                if let dash = dashState {
                    source.draw = { ctx, w, h in DashRenderer.draw(dash.snapshot, in: ctx, width: w, height: h) }
                    // Frames per second for what's on the dash right now.
                    source.frameRate = { [weak self] in
                        let s = dash.snapshot
                        let saver = s.powerSaver ? 0.5 : 1.0
                        let nearTurn = (s.nav?.distanceToTurn ?? .greatestFiniteMagnitude) < 400
                        // Eco: 3 fps near a turn, 2 fps navigating, 1 fps (the clock) otherwise.
                        if s.layout.mode == .eco {
                            guard s.nav != nil else { return 1 }
                            return (nearTurn ? 3 : 2) * saver
                        }
                        // 15 fps on screen while riding (the map moves every frame), 10 locked,
                        // ~3 parked with nothing moving.
                        let moving = nearTurn || s.nav != nil || (s.speedKmh ?? 0) > 5
                        let want = (moving ? (s.foreground ? 15 : 10) : 3) * saver
                        // Never faster than the dash keeps up with: extra frames only queue up.
                        return min(want, self?.dashRate ?? want)
                    }
                }
                // At most one frame waiting for the dash; the next is encoded when it is taken.
                source.hasRoom = { [weak self] in
                    guard let self else { return true }
                    return self.queuedLock.withLock { self.queued } < 2
                }
                source.onLog = { [weak self] msg in
                    self?.queue.async { [weak self] in self?.report(msg) }
                }
                do {
                    try source.start(width: width, height: height)
                    encoder = source
                    dashState?.update { $0.streaming = true }
                    startStallTimer()
                    report("H.264 test encoder started")
                } catch { report("H.264 encoder failed: \(error)") }
            }
            encoder?.requestKeyframe()
            send(MediaRequest(113), to: conn)
            report("Media start acknowledged (112 → 113)")
        case 114:
            requests += 1
            if !frames.isEmpty {
                let frame = frames.removeFirst()
                sendRawFrame(frame, to: conn)
                sent += 1
            } else {
                // Do not send an empty frame. Deliver the next generated AU to this request.
                if waiters.count < 8 { waiters.append(conn) }
            }
        case 32: break // bike touchscreen: not part of this first PoC
        default:
            report("Unhandled media request \(req.command)")
        }
    }

    private func gotEncodedFrame(_ frame: Data) {
        lastFrameAt = .now()
        countFrames()
        // Keyframe AUs start with SPS (NAL type 7) after the Annex-B start code.
        let key = frame.count > 4 && frame[frame.startIndex + 4] & 0x1f == 7
        if key { lastKeyframe = frame; awaitingKeyframe = false }
        if awaitingKeyframe { dropped += 1; return }
        if !waiters.isEmpty { sendRawFrame(frame, to: waiters.removeFirst()); sent += 1; return }
        frames.append(frame)
        // The dash is behind. Dropping one frame from the middle of an H.264 stream breaks
        // every frame after it, so drop the backlog and restart from a keyframe instead.
        if frames.count > 4 {
            dropped += frames.count
            frames.removeAll()
            awaitingKeyframe = true
            encoder?.requestKeyframe()
        }
    }

    /// Every 10 s: the rate the dash asks for frames, and what was sent or dropped.
    private func countFrames() {
        guard DispatchTime.now() > countedAt + .seconds(10) else { return }
        let rate = Double(requests) / 10
        // The dash asks for the next frame after each one it gets, so its rate follows ours.
        // Cut back to what it took when it fell behind; creep up again while it keeps up.
        rateLock.withLock { rateCap = dropped > 0 ? max(5, rate) : min(30, rateCap + 3) }
        if dropped > 0 || rate < 9 {
            report("Dash asked for \(requests) frames in 10 s (\(String(format: "%.1f", rate)) fps), sent \(sent), dropped \(dropped)")
        }
        requests = 0; sent = 0; dropped = 0; countedAt = .now()
    }
    /// If the encoder stalls (e.g. while backgrounded), answer pending 114 requests with the
    /// last keyframe so the dash keeps the stream open instead of timing out.
    private func startStallTimer() {
        stallTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            guard let self, !self.waiters.isEmpty, let keyframe = self.lastKeyframe,
                  DispatchTime.now() > self.lastFrameAt + .milliseconds(500) else { return }
            self.lastFrameAt = .now()
            self.sendRawFrame(keyframe, to: self.waiters.removeFirst())
        }
        timer.resume(); stallTimer = timer
    }
    private func sendRawFrame(_ frame: Data, to conn: NWConnection) {
        guard frame.count < 5_000_000 else { return }
        var bytes: [UInt8] = []
        ByteWire.append32(UInt32(frame.count), to: &bytes)
        conn.send(content: Data(bytes) + frame, completion: .contentProcessed { _ in })
        if frame.first == 0 { /* Annex-B AU sent */ }
    }
    private func send(_ frame: PXCFrame, to conn: NWConnection) {
        conn.send(content: frame.encode(), completion: .contentProcessed { [weak self] err in
            if let err { self?.report("PXC send error: \(err)") }
        })
    }
    private func send(_ frame: MediaRequest, to conn: NWConnection) {
        conn.send(content: frame.encode(), completion: .contentProcessed { _ in })
    }
    private func jsonData(_ json: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data()
    }
    private func remove(_ client: Client) {
        connections.removeValue(forKey: ObjectIdentifier(client.connection))
        if carData === client.connection {
            carData = nil; sessionStatus?.cancel(); sessionStatus = nil
            report("CAR_DATA link closed")
        }
        if carCtrl === client.connection { carCtrl = nil; report("CAR_CTRL link closed") }
        waiters.removeAll { $0 === client.connection }
        // Bike switched off (both media sockets gone): stop encoding into the void. The next
        // media start (112, on :10921) creates a fresh encoder. A lone video-socket reconnect
        // keeps the encoder, since no new 112 would follow.
        if client.port == 10920 || client.port == 10921,
           !connections.values.contains(where: { $0.port == 10920 || $0.port == 10921 }) {
            stopVideo()
        }
        updateLink()
    }

    private func stopVideo() {
        guard encoder != nil else { return }
        encoder?.stop(); encoder = nil
        stallTimer?.cancel(); stallTimer = nil
        dashState?.update { $0.streaming = false }
        frames.removeAll(); awaitingKeyframe = false
        lastKeyframe = nil
        report("Video stopped (dash closed the stream)")
    }
    private func stopInternal() {
        isRunning = false
        heartbeat?.cancel(); heartbeat = nil
        retryTimer?.cancel(); retryTimer = nil
        sessionStatus?.cancel(); sessionStatus = nil
        browser?.cancel(); browser = nil
        probeConnection?.cancel(); probeConnection = nil
        listeners.forEach { $0.cancel() }; listeners.removeAll()
        for c in connections.values { c.connection.cancel() }
        connections.removeAll()
        carData = nil; carCtrl = nil
        updateLink()
        waiters.removeAll()
        stopVideo()
        frames.removeAll(); awaitingKeyframe = false
        stallTimer?.cancel(); stallTimer = nil
        lastKeyframe = nil
        rsa = nil
        channel = ""
        report("Stopped")
    }
}
