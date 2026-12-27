import Foundation

/// The numeric codes match the fixed render table in AudnextDSP.c.
enum SoundPreset: Int, CaseIterable, Identifiable, Sendable {
  case original, bass, clear, level, quiet, sleep, focus, bright, warm, wide, live, theater, valley, suspense
  var id: Int { rawValue }
  var title: String {
    switch self {
    case .original: "原声"
    case .bass: "超重低音"
    case .clear: "清澈人声"
    case .level: "音量均衡"
    case .quiet: "底噪抑制"
    case .sleep: "助眠音效"
    case .focus: "人声聚焦"
    case .bright: "高频提亮"
    case .warm: "深沉抒情"
    case .wide: "宽广声场"
    case .live: "现场环境"
    case .theater: "剧院混响"
    case .valley: "山谷混响"
    case .suspense: "恐怖悬疑"
    }
  }

  var summary: String {
    switch self {
    case .original: "保留录音的原始音色"
    case .bass: "增强低频的厚度和力度"
    case .clear: "收紧低频，突出对白的咬字"
    case .level: "缩小对白和配乐的音量差"
    case .quiet: "降低停顿间的背景杂音"
    case .sleep: "柔化高频和突然的强音"
    case .focus: "突出居中的人声"
    case .bright: "提升偏暗录音的明亮度"
    case .warm: "增强中低频，柔化齿音"
    case .wide: "增强立体声的空间感"
    case .live: "加入短促的反射声"
    case .theater: "模拟剧场的空间余音"
    case .valley: "让回声在空旷处延展"
    case .suspense: "低沉音色搭配延迟回声"
    }
  }

  var icon: String {
    switch self {
    case .original: "waveform"
    case .bass: "hifispeaker"
    case .clear: "mic"
    case .level: "slider.horizontal.3"
    case .quiet: "speaker.wave.1"
    case .sleep: "moon.stars"
    case .focus: "person.wave.2"
    case .bright: "sun.max"
    case .warm: "flame"
    case .wide: "headphones"
    case .live: "music.mic"
    case .theater: "theatermasks"
    case .valley: "mountain.2"
    case .suspense: "cloud.moon"
    }
  }
}

enum ProcessingState: Sendable, Equatable {
  case inactive, preparing, available, hls, unsupported
}
