@preconcurrency import AVFoundation
// Tap lifecycle adapted from AudioBooth/Screens/BookPlayer/AudioPlayer.swift.
// This Source Code Form is subject to the terms of the Mozilla Public License,
// v. 2.0. If a copy of the MPL was not distributed with this file, You can
// obtain one at https://mozilla.org/MPL/2.0/.
import AudioToolbox
import MediaToolbox

/// The tap retains its own context. Render-only format fields are set in
/// prepare; the main actor communicates with the render thread via C atomics.
private final class EffectKernel {
  let processor: OpaquePointer
  private var bufferCount = 0
  private var stride = 1
  private var frameBytes = 0

  init?() {
    guard let processor = an_dsp_create() else { return nil }
    self.processor = processor
  }

  deinit { an_dsp_dispose(processor) }

  private func prepare(_ format: AudioStreamBasicDescription) {
    an_dsp_unprepare(processor)
    bufferCount = 0
    let flags = format.mFormatFlags
    let floating = flags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
    let signed = flags & kAudioFormatFlagIsSignedInteger != 0 && format.mBitsPerChannel == 16
    let planar = flags & kAudioFormatFlagIsNonInterleaved != 0
    let channels = Int(format.mChannelsPerFrame)
    guard format.mFormatID == kAudioFormatLinearPCM, flags & kAudioFormatFlagIsBigEndian == 0,
      floating || signed, channels == 1 || channels == 2
    else { return }
    stride = planar ? 1 : channels
    frameBytes = stride * (floating ? 4 : 2)
    guard Int(format.mBytesPerFrame) == frameBytes,
      an_dsp_prepare(processor, format.mSampleRate, Int32(channels), floating)
    else { return }
    bufferCount = planar ? channels : 1
  }

  private func process(_ audio: UnsafeMutablePointer<AudioBufferList>, frames: Int, start: CMTime) {
    let buffers = UnsafeMutableAudioBufferListPointer(audio)
    guard bufferCount > 0, buffers.count == bufferCount, frames > 0, frames <= Int(Int32.max) else { return }
    for i in 0..<bufferCount {
      guard buffers[i].mData != nil, Int(buffers[i].mDataByteSize) >= frames * frameBytes,
        Int(buffers[i].mNumberChannels) == stride
      else { return }
    }
    let seconds = start.seconds
    let time: Int64 =
      seconds.isFinite && seconds >= 0 && seconds < 9_007_199_254_740 ? Int64((seconds * 1000).rounded()) : -1
    an_dsp_render(
      processor,
      buffers[0].mData,
      bufferCount == 2 ? buffers[1].mData : nil,
      Int32(stride),
      Int64(frames),
      time
    )
  }

  func makeTap() -> MTAudioProcessingTap? {
    let retained = Unmanaged.passRetained(self)
    var callbacks = MTAudioProcessingTapCallbacks(
      version: kMTAudioProcessingTapCallbacksVersion_0,
      clientInfo: retained.toOpaque()
    ) { _, info, storage in
      storage.pointee = info
    } finalize: { tap in
      Unmanaged<EffectKernel>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
    } prepare: { tap, _, format in
      let kernel = Unmanaged<EffectKernel>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
      kernel.prepare(format.pointee)
    } unprepare: { tap in
      let kernel = Unmanaged<EffectKernel>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
      an_dsp_unprepare(kernel.processor)
    } process: { tap, frames, _, audio, produced, flags in
      var time = CMTimeRange.invalid
      let result = MTAudioProcessingTapGetSourceAudio(tap, frames, audio, flags, &time, produced)
      guard result == noErr else { produced.pointee = 0; return }
      let kernel = Unmanaged<EffectKernel>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
      kernel.process(audio, frames: produced.pointee, start: time.start)
    }
    var tap: MTAudioProcessingTap?
    guard
      MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        == noErr
    else {
      retained.release()
      return nil
    }
    return tap
  }
}

@MainActor
final class ItemEffects {
  private let hls: Bool
  private weak var item: AVPlayerItem?
  private var kernel: EffectKernel?
  private var attaching: Task<Void, Never>?
  private var unsupported = false
  private var enabled = false
  private var attachedAt: ContinuousClock.Instant?

  init(item: AVPlayerItem, source: AudioSource) {
    self.item = item
    if case .stream(let access) = source { hls = access.url.path.contains("/manifests/") } else { hls = false }
  }

  var state: ProcessingState {
    if hls { return .hls }
    if !enabled { return .inactive }
    if unsupported { return .unsupported }
    if let kernel, an_dsp_ready(kernel.processor) { return .available }
    if let attachedAt, attachedAt.duration(to: .now) > .seconds(4), item?.status == .readyToPlay { return .unsupported }
    return .preparing
  }

  func configure(_ preset: SoundPreset, fast: Bool, meter: Bool) {
    enabled = preset != .original || fast
    if let kernel {
      an_dsp_select(kernel.processor, Int32(preset.rawValue), fast)
      an_dsp_metering(kernel.processor, meter)
      return
    }
    guard !hls, enabled || meter, !unsupported, let item else { return }
    guard let context = EffectKernel() else { unsupported = true; return }
    kernel = context
    an_dsp_select(context.processor, Int32(preset.rawValue), fast)
    an_dsp_metering(context.processor, meter)
    attaching = Task { [weak self, weak item] in
      guard let item else { return }
      let track = try? await item.asset.loadTracks(withMediaType: .audio).first
      guard let self, !Task.isCancelled, self.item === item else { return }
      guard let track, let tap = context.makeTap() else { unsupported = true; return }
      let params = AVMutableAudioMixInputParameters(track: track)
      params.audioTapProcessor = tap
      let mix = AVMutableAudioMix()
      mix.inputParameters = [params]
      item.audioMix = mix
      attachedAt = .now
    }
  }

  func reset() { if let kernel { an_dsp_reset(kernel.processor) } }

  func level(at time: Int64) -> Float? {
    guard let kernel else { return nil }
    let level = an_dsp_level(kernel.processor, time)
    return level >= 0 ? level : nil
  }

  func quiet(at time: Int64) -> Bool {
    guard let kernel else { return false }
    return an_dsp_quiet(kernel.processor, time)
  }

  func cancel() {
    attaching?.cancel()
    item = nil
  }
}
