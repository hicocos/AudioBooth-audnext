import SwiftUI

struct EffectsPanel: View {
  @Environment(ReaderContext.self) private var reader
  @Environment(\.readerMotion) private var motion
  @Environment(\.dismiss) private var dismiss
  @Namespace private var selection

  var body: some View {
    @Bindable var settings = reader.settings
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          VStack(alignment: .leading, spacing: 8) {
            Toggle("快节奏", isOn: $settings.fastPace)
              .onChange(of: settings.fastPace) { _, value in
                reader.player.output.setEffects(settings.preset, fast: value)
              }
            Text("加速连续的静音，保留短暂停顿。可和任意音效一起开启。")
              .font(.caption).foregroundStyle(Color.muted)
          }.readerCard()
          if reader.player.processing == .hls {
            Label("当前为 HLS 流，采用原声。切回文件音源后自动应用选择。", systemImage: "info.circle")
              .font(.footnote).foregroundStyle(Color.muted)
          } else if reader.player.processing == .unsupported {
            Label("当前音频格式无法应用音效，正在使用原声。", systemImage: "info.circle")
              .font(.footnote).foregroundStyle(Color.muted)
          } else if reader.player.processing == .preparing {
            ProgressView("正在接入音效").font(.caption)
          }
          HStack {
            Text("音效").font(.headline)
            Spacer()
            Button("恢复原声") { apply(.original) }.disabled(settings.preset == .original)
          }
          Text(settings.preset.title + " · " + settings.preset.summary).font(.subheadline).foregroundStyle(Color.muted)
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
            ForEach(SoundPreset.allCases.filter { $0 != .original }) { effect in tile(effect) }
          }
          Text("选择按账号保存在此 iPhone。支持本机、直放和重封装的单声道或立体声文件，HLS 采用原声。")
            .font(.caption).foregroundStyle(Color.muted)
        }.padding(20)
      }
      .readerPage("音效")
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
    .presentationDetents([.large])
  }

  private func tile(_ preset: SoundPreset) -> some View {
    let selected = reader.settings.preset == preset
    return Button {
      apply(preset)
    } label: {
      VStack(spacing: 9) {
        Image(systemName: preset.icon).font(.title3)
        Text(preset.title).font(.subheadline.weight(.medium)).lineLimit(2)
      }.frame(maxWidth: .infinity, minHeight: 86)
        .foregroundStyle(selected ? Color.onForest : Color.ink)
        .background {
          if selected {
            RoundedRectangle(cornerRadius: 16).fill(Color.forest).matchedGeometryEffect(id: "preset", in: selection)
          }
        }.background(Color.card, in: RoundedRectangle(cornerRadius: 16))
    }.buttonStyle(.plain).accessibilityHint(preset.summary)
      .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func apply(_ value: SoundPreset) {
    withAnimation(motion ? .snappy(duration: 0.24) : nil) { reader.settings.preset = value }
    reader.player.output.setEffects(value, fast: reader.settings.fastPace)
  }
}
