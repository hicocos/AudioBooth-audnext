import SwiftUI

struct MembershipOffers: View {
  let wallet: MembershipWallet
  let select: (MembershipOrder) -> Void
  @State private var text = ""

  var body: some View {
    Section {
      ForEach([7, 30, 365], id: \.self) { days in
        if let amount = wallet.price(days: days) {
          Button {
            if let order = MembershipOrder(days, wallet: wallet) { select(order) }
          } label: {
            LabeledContent("续期 \(days) 天", value: "\(amount) 积分")
          }.disabled(wallet.balance < amount)
        }
      }
      HStack {
        TextField("自选 1 至 3650 天", text: $text).keyboardType(.numberPad)
          .accessibilityLabel("自选续期天数")
        if !text.isEmpty {
          Button("清除", systemImage: "xmark.circle.fill") { text = "" }
            .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(Color.muted)
        }
      }
      if !text.isEmpty {
        if let days = MembershipOrder.parseDays(text), let price = wallet.price(days: days) {
          Button {
            if let order = MembershipOrder(days, wallet: wallet) { select(order) }
          } label: {
            LabeledContent("续期 \(days) 天", value: "\(price) 积分")
          }.disabled(wallet.balance < price)
          if price > wallet.balance { Text("积分余额不足。").font(.caption).foregroundStyle(Color.rust) }
        } else {
          Text("请填写 1 至 3650 之间的整数。").font(.caption).foregroundStyle(Color.rust)
        }
      }
    } header: {
      Text("积分续期")
    } footer: {
      Text("每天 \(wallet.pointsPerDay) 积分，恰好 7、30 或 365 天时按站点折扣计价。确认后才会扣分。")
    }
  }
}
