import AVFoundation
import Foundation
import Speech

/// Each hold owns one microphone tap and one offline SpeechAnalyzer session.
@MainActor
final class SpeechEngine {
  private var locale: Locale?
  private var mic: AVAudioEngine?
  private var continuation: AsyncStream<AVReadOnlyAudioPCMBuffer>.Continuation?
  private var recognition: Task<String, Error>?
  private var generation = 0

  private enum Failure: String, LocalizedError {
    case model = "请先在系统键盘设置里下载普通话听写语言。"
    case permission = "请允许使用麦克风。"
    case audio = "麦克风不可用，或音频格式发生变化。"
    case noSpeech = "未识别到语音。"
    case busy = "上一次识别尚未结束。"
    var errorDescription: String? { rawValue }
  }

  /// No audio input is opened and no assets are downloaded here.
  func prepare() async throws {
    guard SpeechTranscriber.isAvailable,
      let resolved = await SpeechTranscriber.supportedLocale(
        equivalentTo: Locale(identifier: "zh_CN")),
      await SpeechTranscriber.installedLocales.contains(where: {
        $0.identifier == resolved.identifier
      })
    else { throw Failure.model }
    locale = resolved
  }

  func begin(fast: Bool) throws {
    guard let locale else { throw Failure.model }
    guard recognition == nil else { throw Failure.busy }
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      throw Failure.permission
    }
    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.audio }
    let (audio, sink) = AsyncStream.makeStream(of: AVReadOnlyAudioPCMBuffer.self)
    // Only enqueue immutable frames on the realtime thread.
    try input.installAudioTap(
      onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate * 0.10),
      format: nil
    ) { buffer, _ in
      sink.yield(buffer)
    }
    do {
      try engine.start()
    } catch {
      input.removeTap(onBus: 0)
      sink.finish()
      throw error
    }
    mic = engine
    continuation = sink
    recognition = Task.detached(priority: .userInitiated) {
      try await Self.transcribe(audio, locale: locale, source: format, fast: fast)
    }
  }

  func finish() async throws -> String {
    guard let task = recognition, mic != nil else { throw Failure.noSpeech }
    let original = generation
    stopInput()
    defer { if generation == original { recognition = nil } }
    let result = try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
    guard generation == original, !Task.isCancelled else { throw CancellationError() }
    return result
  }

  func cancel() {
    generation &+= 1
    stopInput()
    recognition?.cancel()
    recognition = nil
  }

  private func stopInput() {
    mic?.inputNode.removeTap(onBus: 0)
    // Let the analyzer drain the last buffers while Core Audio stops the device.
    continuation?.finish()
    continuation = nil
    mic?.stop()
    mic = nil
  }

  nonisolated static func transcribe(
    _ audio: AsyncStream<AVReadOnlyAudioPCMBuffer>,
    locale: Locale, source: AVAudioFormat, fast: Bool
  ) async throws -> String {
    var preset = SpeechTranscriber.Preset.transcription
    if fast { preset.reportingOptions.insert(.fastResults) }
    let recognizer = SpeechTranscriber(locale: locale, preset: preset)
    let analyzer = SpeechAnalyzer(
      modules: [recognizer], options: .init(priority: .userInitiated, modelRetention: .lingering))
    guard let target = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [recognizer]),
      let converter = AVAudioConverter(from: source, to: target)
    else { throw Failure.audio }
    converter.primeMethod = .none
    let results = Task {
      var output = ""
      for try await result in recognizer.results where result.isFinal {
        output += String(result.text.characters)
      }
      return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let (stream, sink) = AsyncStream.makeStream(of: AnalyzerInput.self)
    defer {
      sink.finish()
      results.cancel()
    }
    do {
      try await analyzer.start(inputSequence: stream)
      var frames = 0
      var level = AudioLevel(sampleRate: target.sampleRate)
      for await raw in audio {
        try Task.checkCancellation()
        guard raw.format.isEqual(source) else { throw Failure.audio }
        let input = AVAudioPCMBuffer(copying: raw)
        let count =
          AVAudioFrameCount(ceil(Double(input.frameLength) * target.sampleRate / source.sampleRate))
          + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: count) else {
          throw Failure.audio
        }
        var provided = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, status in
          if provided {
            status.pointee = .noDataNow
            return nil
          }
          status.pointee = .haveData
          provided = true
          return input
        }
        if let error { throw error }
        guard status != .error else { throw Failure.audio }
        if output.frameLength > 0 {
          frames += Int(output.frameLength)
          level.observe(output)
          sink.yield(AnalyzerInput(buffer: output))
        }
      }
      try Task.checkCancellation()
      guard Double(frames) >= 0.18 * target.sampleRate, level.hasSignal else {
        throw Failure.noSpeech
      }
      sink.finish()
      try await analyzer.finalizeAndFinishThroughEndOfInput()
      let text = try await results.value
      guard text.rangeOfCharacter(from: .alphanumerics) != nil else { throw Failure.noSpeech }
      return text
    } catch {
      await analyzer.cancelAndFinishNow()
      throw error
    }
  }
}

/// A transcriber can produce a word even for a stream of zeros. Require four
/// 20 ms windows above roughly -54 dBFS. This filters silence, not all noise.
struct AudioLevel {
  private let window: Int
  private var samples = 0
  private var energy: Float = 0
  private var activeWindows = 0
  var hasSignal: Bool { activeWindows >= 4 }

  init(sampleRate: Double) {
    window = max(1, Int(sampleRate * 0.020))
  }

  mutating func observe(_ buffer: AVAudioPCMBuffer) {
    guard !hasSignal else { return }
    let step = buffer.stride
    if let channels = buffer.int16ChannelData {
      for i in 0..<Int(buffer.frameLength) {
        add(Float(channels[0][i * step]) / 32768)
        if hasSignal { return }
      }
    } else if let channels = buffer.floatChannelData {
      for i in 0..<Int(buffer.frameLength) {
        add(channels[0][i * step])
        if hasSignal { return }
      }
    }
  }

  private mutating func add(_ value: Float) {
    energy += value * value
    samples += 1
    if samples == window {
      if energy >= Float(window) * 0.002 * 0.002 { activeWindows += 1 }
      samples = 0
      energy = 0
    }
  }
}
