import CoreMedia
import VideoToolbox

/// The Mac's hardware H.264 encoder, set up so that every picture that goes
/// in comes straight out again. All programs share that hardware, and when
/// they keep it busy a picture can take seconds.
final class VideoEncoder {
    struct Output {
        let data: Data       // Annex B, with parameter sets on key frames
        let key: Bool
        let codec: String?   // like avc1.640033, on key frames
    }

    private var session: VTCompressionSession?
    private let queue: DispatchQueue
    private var count: Int64 = 0

    /// For the benchmark: SM_STALL_MS makes the hardware sit on every 150th picture.
    private static let stall = (Double(ProcessInfo.processInfo.environment["SM_STALL_MS"] ?? "") ?? 0) / 1000

    /// `kinds` counts down from the best encoder to whatever this Mac has: Apple
    /// silicon takes the first, older Intel Macs may not.
    init(width: Int, height: Int, fps: Int, bitrate: Int, kinds: Range<Int> = 0..<3, queue: DispatchQueue) throws {
        self.queue = queue
        let specs: [[CFString: Any]] = [
            [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
             kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true],
            [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true],
            [:],
        ]
        var made: VTCompressionSession?
        var status = OSStatus(-1)
        for spec in specs[kinds] where made == nil {
            status = VTCompressionSessionCreate(
                allocator: nil, width: Int32(width), height: Int32(height),
                codecType: kCMVideoCodecType_H264, encoderSpecification: spec as CFDictionary,
                imageBufferAttributes: nil, compressedDataAllocator: nil,
                outputCallback: nil, refcon: nil, compressionSessionOut: &made)
        }
        guard let made else { throw ScreenError("The video encoder did not start (\(status))") }
        session = made
        set(kVTCompressionPropertyKey_RealTime, true)
        set(kVTCompressionPropertyKey_AllowFrameReordering, false)
        set(kVTCompressionPropertyKey_MaxFrameDelayCount, 0)  // ignored by the first kind, which never waits
        set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, fps)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 1_000_000)  // only when asked
        set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, true)
        set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_sRGB)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        setBitrate(bitrate)
        VTCompressionSessionPrepareToEncodeFrames(made)
    }

    private func set(_ key: CFString, _ value: Any) {
        guard let session else { return }
        VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
    }

    func setBitrate(_ bits: Int) { set(kVTCompressionPropertyKey_AverageBitRate, bits) }

    /// The finest quantiser to use, 1 to 51. Without it the encoder spends
    /// whatever the bitrate allows, several times more for hardly a difference.
    func setDetail(_ finest: Int) { set(kVTCompressionPropertyKey_MinAllowedFrameQP, finest) }

    /// Below this many bits a second the encoder leaves out pictures.
    static func leastBitrate(width: Int, height: Int, fps: Int) -> Int { Int(Double(width * height * fps) * 0.045) }

    /// The first encoder of a process takes 0.3 s to make, later ones a few ms.
    static func wake() {
        _ = try? VideoEncoder(width: 1280, height: 800, fps: 60, bitrate: 8_000_000, queue: DispatchQueue(label: "second-monitor.wake"))
    }

    deinit { stop() }

    /// `quantiser` sets the quality of this picture. `done` runs on the queue;
    /// nil means the encoder skipped it.
    func encode(_ buffer: CVPixelBuffer, key: Bool, quantiser: Int? = nil, done: @escaping (Output?) -> Void) {
        guard let session else { return done(nil) }
        count += 1
        var options: [CFString: Any] = [:]
        if key { options[kVTEncodeFrameOptionKey_ForceKeyFrame] = true }
        if let quantiser { options[kVTEncodeFrameOptionKey_BaseFrameQP] = quantiser }
        let time = CMTime(value: Int64(Clock.now * 1000), timescale: 1_000_000)
        let late = count % 150 == 0 ? Self.stall : 0
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: buffer, presentationTimeStamp: time, duration: .invalid,
            frameProperties: options.isEmpty ? nil : options as CFDictionary, infoFlagsOut: nil
        ) { [queue] status, _, sample in
            let out = status == noErr ? sample.flatMap(Self.unpack) : nil
            if late > 0 { queue.asyncAfter(deadline: .now() + late) { done(out) } } else { queue.async { done(out) } }
        }
        if status != noErr { queue.async { done(nil) } }
    }

    private static func unpack(_ sample: CMSampleBuffer) -> Output? {
        guard let block = CMSampleBufferGetDataBuffer(sample),
              let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
            as? [[CFString: Any]])?.first
        let key = !((info?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        var data = Data()
        var codec: String?
        let start: [UInt8] = [0, 0, 0, 1]
        if key {
            for i in 0..<2 {
                var p: UnsafePointer<UInt8>?
                var n = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: i, parameterSetPointerOut: &p,
                    parameterSetSizeOut: &n, parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil) == noErr, let p else { return nil }
                if i == 0 { codec = String(format: "avc1.%02x%02x%02x", p[1], p[2], p[3]) }
                data.append(contentsOf: start)
                data.append(p, count: n)
            }
        }
        let length = CMBlockBufferGetDataLength(block)
        var bytes = [UInt8](repeating: 0, count: length)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length,
                                         destination: &bytes) == noErr else { return nil }
        guard let body = annexB(bytes) else { return nil }
        data.append(body)
        return Output(data: data, key: key, codec: codec)
    }

    /// Length prefixes become start codes, which browsers take directly.
    static func annexB(_ bytes: [UInt8]) -> Data? {
        var out = Data(capacity: bytes.count)
        var at = 0
        while at + 4 <= bytes.count {
            let n = bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
            guard n > 0, at + 4 + n <= bytes.count else { return nil }
            out.append(contentsOf: [0, 0, 0, 1])
            out.append(contentsOf: bytes[at + 4..<at + 4 + n])
            at += 4 + n
        }
        return at == bytes.count ? out : nil
    }

    func stop() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
    }
}
