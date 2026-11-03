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
    /// Encoder ticks (100 ms each) between frames: 1 = 10 fps, 3 ≈ 3 fps when nothing moves.
    var frameInterval: () -> Int = { 1 }
    private var tick = 0
    private var intervalUsed = 1
    private var session: VTCompressionSession?
    private var lastFailure: OSStatus = noErr
    private let fallback = PCMH264Encoder()
    private var fallbackTick = 0
    private var usingFallback = false
    private var lastOutputAt = DispatchTime.now()
    private var watchdogLogged = false
    private var hwFrames = 0
    private var swFrames = 0
    private var statsAt = DispatchTime.now()
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "ridescreen.encoder")
    private var frameIndex: Int64 = 0
    private var width = 800
    private var height = 384

    func start(width w: Int, height h: Int) throws {
        stop()
        width = w; height = h; frameIndex = 0
        session = try makeSession()
        lastOutputAt = .now()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(100))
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
                             value: NSNumber(value: 10))
        // A keyframe every ~2 s instead of every second: fewer big frames, steadier quality.
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_MaxKeyFrameInterval,
                             value: NSNumber(value: 20))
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
        tick += 1
        intervalUsed = max(1, frameInterval())
        // In the background a recreated hardware session can accept frames yet emit nothing.
        if let s = session, DispatchTime.now() > lastOutputAt + .milliseconds(1500) {
            if !watchdogLogged { watchdogLogged = true; onLog?("Hardware encoder produced no output for 1.5 s") }
            VTCompressionSessionInvalidate(s)
            session = nil
        }
        guard let s = session else { encodeFallback(); return }
        guard tick % intervalUsed == 0 || forceKeyframeNext, let frame = drawFrame() else { return }
        let time = CMTime(value: frameIndex, timescale: 10)
        let force: CFDictionary? = forceKeyframeNext
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        forceKeyframeNext = false
        var flags = VTEncodeInfoFlags()
        let status = VTCompressionSessionEncodeFrame(s, imageBuffer: frame,
                                                     presentationTimeStamp: time,
                                                     duration: CMTime(value: 1, timescale: 10),
                                                     frameProperties: force,
                                                     sourceFrameRefcon: nil,
                                                     infoFlagsOut: &flags)
        if status == noErr {
            frameIndex += 1
            lastFailure = noErr
            return
        }
        // iOS invalidates hardware encoder sessions while the app is backgrounded (-12903).
        if status != lastFailure { onLog?("H.264 hardware encode failed (\(status))"); lastFailure = status }
        VTCompressionSessionInvalidate(s)
        session = nil
        forceKeyframeNext = true
    }

    /// Software I_PCM frames at 2 fps until the hardware encoder can be recreated (every 2 s).
    private func encodeFallback() {
        fallbackTick += 1
        if fallbackTick % 20 == 0, let restored = try? makeSession() {
            session = restored
            lastOutputAt = .now()
            forceKeyframeNext = true
            return
        }
        // 2 fps while moving/navigating, 1 fps otherwise: each software frame is ~430 KB.
        guard fallbackTick % (intervalUsed > 1 ? 10 : 5) == 0,
              let frame = drawFrame(), let unit = fallback.encode(frame) else { return }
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
        if hwFrames < 80 / intervalUsed {
            onLog?("Video last 10 s: \(hwFrames) hardware + \(swFrames) software frames")
        }
        hwFrames = 0; swFrames = 0; statsAt = .now()
    }

    private func drawFrame() -> CVPixelBuffer? {
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var out: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                  kCVPixelFormatType_32BGRA, attrs as CFDictionary, &out) == kCVReturnSuccess,
              let out else { return nil }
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
