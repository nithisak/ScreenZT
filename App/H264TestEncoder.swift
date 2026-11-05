// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import Foundation
import CoreGraphics
import CoreVideo
import CoreMedia
import VideoToolbox

/// Encodes a real animated test card. The resulting data is raw Annex-B H.264
/// (SPS/PPS before IDR), which the dash requests with media cmd 114.
final class H264TestEncoder {
    var onAccessUnit: ((Data) -> Void)?
    var onLog: ((String) -> Void)?
    /// Draws the frame content (context, width, height). Nil keeps the built-in test card.
    var draw: ((CGContext, Int, Int) -> Void)?
    /// Frames per second wanted right now (asked every tick, so it can change any time).
    var frameRate: () -> Double = { 10 }
    /// False while frames are already waiting for the dash: the dash pulls one frame at a
    /// time, so encoding ahead only builds a backlog that later has to be thrown away.
    var hasRoom: () -> Bool = { true }
    private var rateUsed = 10.0
    private var lastFrameTime = 0.0
    private var lastFallbackFrame = 0.0
    private var lastRestoreTry = 0.0
    private var startTime = 0.0
    /// When the oldest submitted frame still without output was submitted.
    private var awaitingOutputSince: Double?
    /// Seconds on a monotonic clock.
    private var clock: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }
    private var session: VTCompressionSession?
    private var lastFailure: OSStatus = noErr
    private let fallback = PCMH264Encoder()
    private var usingFallback = false
    private var lastOutputAt = DispatchTime.now()
    private var watchdogLogged = false
    private var hwFrames = 0
    private var swFrames = 0
    private var statsAt = DispatchTime.now()
    private var wasIdle = false
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "ridescreen.encoder")
    private var frameIndex: Int64 = 0
    private var width = 800
    private var height = 384

    func start(width w: Int, height h: Int) throws {
        stop()
        width = w; height = h; frameIndex = 0
        session = try makeSession()
        awaitingOutputSince = nil
        lastOutputAt = .now()
        startTime = clock
        // Ticks at 30 Hz; each tick sends a frame only when one is due at the current rate.
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(33))
        t.setEventHandler { [weak self] in self?.encodeOne() }
        timer = t
        t.resume()
    }

    private func makeSession() throws -> VTCompressionSession {
        var newSession: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault,
                                                width: Int32(width), height: Int32(height),
                                                codecType: kCMVideoCodecType_H264,
                                                encoderSpecification: nil,
                                                imageBufferAttributes: nil,
                                                compressedDataAllocator: nil,
                                                outputCallback: Self.compressionCallback,
                                                refcon: Unmanaged.passUnretained(self).toOpaque(),
                                                compressionSessionOut: &newSession)
        guard status == noErr, let newSession else { throw EncoderError.setup(status) }
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_ProfileLevel,
                             value: kVTProfileLevel_H264_Baseline_AutoLevel)
        // The map now moves every frame; 1.2 Mbps broke it into blocks. The bike's Wi-Fi
        // link is local and fast, so give the encoder room.
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_AverageBitRate,
                             value: NSNumber(value: 3_500_000))
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_ExpectedFrameRate,
                             value: NSNumber(value: 15))
        // A keyframe every ~2 s instead of every second: fewer big frames, steadier quality.
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_MaxKeyFrameInterval,
                             value: NSNumber(value: 30))
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration,
                             value: NSNumber(value: 2))
        guard VTCompressionSessionPrepareToEncodeFrames(newSession) == noErr else {
            VTCompressionSessionInvalidate(newSession)
            throw EncoderError.prepare
        }
        return newSession
    }

    func requestKeyframe() {
        queue.async { [weak self] in self?.forceKeyframeNext = true }
    }
    private var forceKeyframeNext = true

    private func encodeOne() {
        logStats()
        rateUsed = max(0.5, min(30, frameRate()))
        // In the background a recreated hardware session can accept frames yet emit nothing.
        // Only frames we actually submitted count: with the dash idle we submit none.
        if let s = session, let since = awaitingOutputSince, clock - since > 1.5 {
            if !watchdogLogged { watchdogLogged = true; onLog?("Hardware encoder produced no output for 1.5 s") }
            VTCompressionSessionInvalidate(s)
            session = nil
            awaitingOutputSince = nil
            lastRestoreTry = clock
        }
        guard let s = session else { encodeFallback(); return }
        let now = clock
        // A frame is due once its interval has passed (with a little slack for timer jitter).
        guard forceKeyframeNext || (now - lastFrameTime >= 1 / rateUsed - 0.012 && hasRoom()),
              let frame = drawFrame() else { return }
        lastFrameTime = now
        let time = CMTime(seconds: now - startTime, preferredTimescale: 600)
        let force: CFDictionary? = forceKeyframeNext
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        forceKeyframeNext = false
        var flags = VTEncodeInfoFlags()
        let status = VTCompressionSessionEncodeFrame(s, imageBuffer: frame,
                                                     presentationTimeStamp: time,
                                                     duration: .invalid,
                                                     frameProperties: force,
                                                     sourceFrameRefcon: nil,
                                                     infoFlagsOut: &flags)
        if status == noErr {
            if awaitingOutputSince == nil { awaitingOutputSince = now }
            frameIndex += 1
            lastFailure = noErr
            return
        }
        // iOS invalidates hardware encoder sessions while the app is backgrounded (-12903).
        if status != lastFailure { onLog?("H.264 hardware encode failed (\(status))"); lastFailure = status }
        VTCompressionSessionInvalidate(s)
        session = nil
        // Give iOS ~2 s before recreating it, as before.
        lastRestoreTry = clock
        forceKeyframeNext = true
    }

    /// Software I_PCM frames at 2 fps until the hardware encoder can be recreated (every 2 s).
    private func encodeFallback() {
        let now = clock
        if now - lastRestoreTry >= 2 {
            lastRestoreTry = now
            if let restored = try? makeSession() {
                session = restored
                lastOutputAt = .now()
                forceKeyframeNext = true
                return
            }
        }
        // 2 fps while moving/navigating, 1 fps otherwise: each software frame is ~430 KB.
        guard now - lastFallbackFrame >= (rateUsed < 5 ? 1 : 0.5), hasRoom(),
              let frame = drawFrame(), let unit = fallback.encode(frame) else { return }
        lastFallbackFrame = now
        if !usingFallback {
            usingFallback = true
            onLog?("Hardware encoder unavailable — software fallback (2 fps, \(unit.count / 1024) KB/frame)")
        }
        frameIndex += 1
        swFrames += 1
        onAccessUnit?(unit)
    }

    /// Every 10 s, report frame counts whenever the stream is not at full hardware rate.
    private func logStats() {
        guard DispatchTime.now() > statsAt + .seconds(10) else { return }
        // Nothing at all usually means the dash stopped asking (bike switched off); one line,
        // not one every 10 s until the sockets time out.
        let idle = hwFrames == 0 && swFrames == 0
        if Double(hwFrames) < rateUsed * 8, !(idle && wasIdle) {
            onLog?("Video last 10 s: \(hwFrames) hardware + \(swFrames) software frames")
        }
        wasIdle = idle
        hwFrames = 0; swFrames = 0; statsAt = .now()
    }

    /// Frames come from a pool instead of a fresh 1.2 MB allocation 15 times a second
    /// (each frame is fully repainted, so reuse is safe).
    private var pool: CVPixelBufferPool?
    private var poolSize = (0, 0)

    private func drawFrame() -> CVPixelBuffer? {
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        if pool == nil || poolSize != (width, height) {
            pool = nil
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
            poolSize = (width, height)
        }
        var out: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out) }
        if out == nil {
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &out)
        }
        guard let out else { return nil }
        CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(out, []) }
        guard let data = CVPixelBufferGetBaseAddress(out),
              let ctx = CGContext(data: data, width: width, height: height,
                                  bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(out),
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue |
                                              CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        if let draw { draw(ctx, width, height); return out }
        ctx.setFillColor(CGColor(red: 0.035, green: 0.07, blue: 0.12, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.7, blue: 0.95, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: 13))
        let percent = CGFloat((frameIndex / 10) % 10) / 10
        ctx.fill(CGRect(x: CGFloat(width) * 0.06, y: CGFloat(height) * 0.19,
                        width: CGFloat(width) * (0.20 + percent * 0.55), height: 20))
        // Visible coded test pattern: stripes move at 10 fps; no network or map needed.
        for i in 0..<9 {
            let x = CGFloat((i * 105 + Int(frameIndex * 6)) % max(width, 1))
            ctx.setFillColor(CGColor(red: 0.15, green: 0.40 + CGFloat(i % 3) * 0.12,
                                     blue: 0.80, alpha: 1))
            ctx.fill(CGRect(x: x, y: CGFloat(height) * 0.55,
                            width: 35, height: CGFloat(height) * 0.23))
        }
        return out
    }

    private static let compressionCallback: VTCompressionOutputCallback = {
        refcon, _, status, _, sampleBuffer in
        guard status == noErr, let refcon, let sampleBuffer,
              CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let owner = Unmanaged<H264TestEncoder>.fromOpaque(refcon).takeUnretainedValue()
        owner.onCompressed(sampleBuffer)
    }

    private func onCompressed(_ sample: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sample),
              let description = CMSampleBufferGetFormatDescription(sample) else { return }
        let byteCount = CMBlockBufferGetDataLength(block)
        guard byteCount > 4 else { return }
        var buffer = [UInt8](repeating: 0, count: byteCount)
        let status = buffer.withUnsafeMutableBytes { pointer in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteCount,
                                       destination: pointer.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.lastOutputAt = .now()
            self.awaitingOutputSince = nil
            self.hwFrames += 1
            if self.usingFallback || self.watchdogLogged {
                self.usingFallback = false
                self.watchdogLogged = false
                self.onLog?("Hardware H.264 encoder restored")
            }
        }
        var i = 0
        var out = Data()
        var containsIDR = false
        while i + 4 <= buffer.count {
            let size = Int(buffer[i]) << 24 | Int(buffer[i+1]) << 16 |
                       Int(buffer[i+2]) << 8 | Int(buffer[i+3])
            i += 4
            guard size > 0, i + size <= buffer.count else { break }
            if buffer[i] & 0x1f == 5 { containsIDR = true }
            out.append(contentsOf: [0, 0, 0, 1])
            out.append(contentsOf: buffer[i..<(i+size)])
            i += size
        }
        if containsIDR {
            var config = Data()
            for idx in 0..<2 {
                var parameterSet: UnsafePointer<UInt8>?
                var parameterSetSize = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(description,
                     parameterSetIndex: idx,
                     parameterSetPointerOut: &parameterSet,
                     parameterSetSizeOut: &parameterSetSize,
                     parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
                     let parameterSet {
                    config.append(contentsOf: [0, 0, 0, 1])
                    config.append(parameterSet, count: parameterSetSize)
                }
            }
            out = config + out
        }
        if !out.isEmpty { onAccessUnit?(out) }
    }

    func stop() {
        timer?.cancel(); timer = nil
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        session = nil
    }

    deinit { stop() }
    enum EncoderError: Error { case setup(OSStatus), prepare }
}
