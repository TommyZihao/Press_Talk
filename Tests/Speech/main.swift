import AVFoundation
import Foundation
import Speech

/// Feed a synthetic recording at its original speed. No microphone or UI access.
@main
struct SpeechCheck {
  static func main() async throws {
    guard CommandLine.arguments.count == 2 else {
      print("请指定用于测试的合成普通话音频文件。")
      exit(2)
    }
    try await SpeechEngine().prepare()
    guard
      let locale = await SpeechTranscriber.supportedLocale(
        equivalentTo: Locale(identifier: "zh_CN"))
    else { exit(2) }

    let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
    let format = file.processingFormat
    precondition(file.length > 0 && Double(file.length) <= 30 * format.sampleRate)
    let size = AVAudioFrameCount(format.sampleRate * 0.1)
    var frames: [AVReadOnlyAudioPCMBuffer] = []
    while file.framePosition < file.length {
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size)!
      try file.read(into: buffer)
      precondition(buffer.frameLength > 0)
      frames.append(AVReadOnlyAudioPCMBuffer(copying: buffer))
    }

    for fast in [false, true] {
      let (input, sink) = AsyncStream.makeStream(of: AVReadOnlyAudioPCMBuffer.self)
      let start = ContinuousClock.now
      let task = Task.detached(priority: .userInitiated) {
        try await SpeechEngine.transcribe(input, locale: locale, source: format, fast: fast)
      }
      var delivered = 0
      for frame in frames {
        delivered += Int(frame.frameLength)
        let time = start + .seconds(Double(delivered) / format.sampleRate)
        try await Task.sleep(until: time, clock: .continuous)
        sink.yield(frame)
      }
      let end = ContinuousClock.now
      sink.finish()
      let text = try await task.value
      let elapsed = end.duration(to: .now)
      print(fast ? "极速" : "标准", elapsed, text)
    }

    // A faint background signal or a single click must not pass the input gate.
    for kind in [AVAudioCommonFormat.pcmFormatInt16, .pcmFormatFloat32] {
      let pcm = AVAudioFormat(
        commonFormat: kind, sampleRate: 16000, channels: 1, interleaved: false)!
      let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 320)!
      buffer.frameLength = 320
      var level = AudioLevel(sampleRate: pcm.sampleRate)
      func feed(_ value: Int16, count: Int) {
        for i in 0..<320 {
          buffer.int16ChannelData?[0][i] = value
          buffer.floatChannelData?[0][i] = Float(value) / 32768
        }
        for _ in 0..<count { level.observe(buffer) }
      }
      feed(0, count: 50)
      feed(40, count: 50)
      feed(1500, count: 1)
      precondition(!level.hasSignal)
      feed(1500, count: 3)
      precondition(level.hasSignal)
    }
    print("静音门限测试通过")
  }
}
