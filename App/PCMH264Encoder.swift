// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import CoreVideo
import Foundation

/// Minimal software H.264 (Baseline) encoder: each frame is one IDR picture made of
/// I_PCM macroblocks, i.e. raw YUV 4:2:0 samples with no compression. iOS denies the
/// hardware encoder in the background (-12903), so this keeps the dash picture moving
/// while the app is backgrounded or the screen is locked. ~1.5 bytes per pixel, so the
/// caller sends it at a low frame rate.
final class PCMH264Encoder {
    private var idrID = 0

    func encode(_ buffer: CVPixelBuffer) -> Data? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let src = base.assumingMemoryBound(to: UInt8.self)
        let mbW = (width + 15) / 16, mbH = (height + 15) / 16

        var slice = BitWriter()
        slice.ue(0)              // first_mb_in_slice
        slice.ue(7)              // slice_type: I (all slices of the picture)
        slice.ue(0)              // pic_parameter_set_id
        slice.bits(0, 4)         // frame_num (log2_max_frame_num = 4)
        slice.ue(idrID)          // idr_pic_id
        slice.bit(0)             // no_output_of_prior_pics_flag
        slice.bit(0)             // long_term_reference_flag
        slice.se(0)              // slice_qp_delta
        slice.ue(1)              // disable_deblocking_filter_idc
        idrID = (idrID + 1) % 2

        var luma = [UInt8](repeating: 0, count: 256)
        var cb = [UInt8](repeating: 0, count: 64)
        var cr = [UInt8](repeating: 0, count: 64)
        // BGRA, little-endian premultipliedFirst: bytes are B, G, R, A.
        func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let p = src + min(y, height - 1) * rowBytes + min(x, width - 1) * 4
            return (Int(p[2]), Int(p[1]), Int(p[0]))
        }
        for my in 0..<mbH {
            for mx in 0..<mbW {
                let x0 = mx * 16, y0 = my * 16
                for j in 0..<16 {
                    for i in 0..<16 {
                        let (r, g, b) = rgb(x0 + i, y0 + j)
                        luma[j * 16 + i] = Self.clip(((66 * r + 129 * g + 25 * b + 128) >> 8) + 16)
                    }
                }
                for j in 0..<8 {
                    for i in 0..<8 {
                        var r = 0, g = 0, b = 0
                        for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                            let s = rgb(x0 + i * 2 + dx, y0 + j * 2 + dy)
                            r += s.0; g += s.1; b += s.2
                        }
                        r /= 4; g /= 4; b /= 4
                        cb[j * 8 + i] = Self.clip(((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128)
                        cr[j * 8 + i] = Self.clip(((112 * r - 94 * g - 18 * b + 128) >> 8) + 128)
                    }
                }
                slice.ue(25)     // mb_type: I_PCM
                slice.align()    // pcm_alignment_zero_bits
                slice.bytes(luma); slice.bytes(cb); slice.bytes(cr)
            }
        }
        slice.trailing()

        var out = [UInt8]()
        out.reserveCapacity(mbW * mbH * 400 + 64)
        Self.appendNAL(0x67, sps(mbW: mbW, mbH: mbH, width: width, height: height), to: &out)
        Self.appendNAL(0x68, pps(), to: &out)
        Self.appendNAL(0x65, slice.data, to: &out)
        return Data(out)
    }

    private func sps(mbW: Int, mbH: Int, width: Int, height: Int) -> [UInt8] {
        var w = BitWriter()
        w.bits(66, 8)            // profile_idc: Baseline
        w.bits(0b1100_0000, 8)   // constraint_set0/1: constrained Baseline
        w.bits(31, 8)            // level_idc 3.1
        w.ue(0)                  // seq_parameter_set_id
        w.ue(0)                  // log2_max_frame_num_minus4
        w.ue(2)                  // pic_order_cnt_type
        w.ue(1)                  // max_num_ref_frames
        w.bit(0)                 // gaps_in_frame_num_value_allowed_flag
        w.ue(mbW - 1)            // pic_width_in_mbs_minus1
        w.ue(mbH - 1)            // pic_height_in_map_units_minus1
        w.bit(1)                 // frame_mbs_only_flag
        w.bit(1)                 // direct_8x8_inference_flag
        let cropRight = (mbW * 16 - width) / 2, cropBottom = (mbH * 16 - height) / 2
        if cropRight > 0 || cropBottom > 0 {
            w.bit(1); w.ue(0); w.ue(cropRight); w.ue(0); w.ue(cropBottom)
        } else {
            w.bit(0)
        }
        w.bit(0)                 // vui_parameters_present_flag
        w.trailing()
        return w.data
    }

    private func pps() -> [UInt8] {
        var w = BitWriter()
        w.ue(0)                  // pic_parameter_set_id
        w.ue(0)                  // seq_parameter_set_id
        w.bit(0)                 // entropy_coding_mode_flag: CAVLC
        w.bit(0)                 // bottom_field_pic_order_in_frame_present_flag
        w.ue(0)                  // num_slice_groups_minus1
        w.ue(0); w.ue(0)         // num_ref_idx_l0/l1_default_active_minus1
        w.bit(0); w.bits(0, 2)   // weighted_pred_flag, weighted_bipred_idc
        w.se(0); w.se(0); w.se(0) // pic_init_qp/qs_minus26, chroma_qp_index_offset
        w.bit(1)                 // deblocking_filter_control_present_flag
        w.bit(0)                 // constrained_intra_pred_flag
        w.bit(0)                 // redundant_pic_cnt_present_flag
        w.trailing()
        return w.data
    }

    private static func clip(_ v: Int) -> UInt8 { UInt8(min(255, max(1, v))) }

    /// Annex-B start code + NAL header + RBSP with emulation-prevention bytes.
    private static func appendNAL(_ header: UInt8, _ rbsp: [UInt8], to out: inout [UInt8]) {
        out.append(contentsOf: [0, 0, 0, 1, header])
        var zeros = 0
        for byte in rbsp {
            if zeros >= 2 && byte <= 3 { out.append(3); zeros = 0 }
            out.append(byte)
            zeros = byte == 0 ? zeros + 1 : 0
        }
    }
}

private struct BitWriter {
    private(set) var data: [UInt8] = []
    private var current: UInt8 = 0
    private var count = 0

    mutating func bit(_ b: Int) {
        current = current << 1 | UInt8(b & 1)
        count += 1
        if count == 8 { data.append(current); current = 0; count = 0 }
    }
    mutating func bits(_ value: Int, _ n: Int) {
        for i in stride(from: n - 1, through: 0, by: -1) { bit(value >> i) }
    }
    mutating func ue(_ v: Int) {
        let x = v + 1
        let length = Int.bitWidth - x.leadingZeroBitCount
        bits(0, length - 1)
        bits(x, length)
    }
    mutating func se(_ v: Int) { ue(v <= 0 ? -2 * v : 2 * v - 1) }
    mutating func align() { while count != 0 { bit(0) } }
    mutating func bytes(_ b: [UInt8]) { data.append(contentsOf: b) }
    mutating func trailing() { bit(1); align() }
}
