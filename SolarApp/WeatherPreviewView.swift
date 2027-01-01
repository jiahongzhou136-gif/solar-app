import SwiftUI

/// 天气背景预览页：手动切换天气类型，实时预览背景 + 卡片 + 雨溅射/雪积累
struct WeatherPreviewView: View {
    @State private var kind: WeatherKind = .rain
    @State private var isNight = false
    @StateObject private var cardFrames = WeatherFrameStore()

    var body: some View {
        ZStack {
            WeatherBackdrop(kind: kind, isNight: isNight)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                mockCard("PV 总输出", "435 W", height: 92)
                HStack(spacing: 14) {
                    mockCard("负载", "1.59 kW", height: 82)
                    mockCard("电网", "0 W", height: 82)
                }
                mockCard("储能电池", "41%", height: 82)
                mockCard("今日能量", "4.2 kWh", height: 72)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 96)

            WeatherOverlay(kind: kind, isNight: isNight, framesStore: cardFrames)

            VStack {
                controlBar
                    .padding(.top, 2)
                Spacer()
            }
        }
        .coordinateSpace(name: "weatherSpace")
        .onPreferenceChange(WeatherCardFrames.self) { cardFrames.update($0) }
        .navigationTitle("天气预览")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func mockCard(_ title: String, _ value: String, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.72))
            Text(value)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
        .modifier(GlassCard(radius: 18))
        .modifier(WeatherCardReporter())
    }

    private var controlBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(WeatherKind.allCases, id: \.self) { k in
                    Button {
                        kind = k
                    } label: {
                        Text(k.label)
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(kind == k ? Color.white : Color.white.opacity(0.16), in: Capsule())
                            .foregroundStyle(kind == k ? Color.black : Color.white)
                    }
                }
                Button {
                    isNight.toggle()
                } label: {
                    Label(isNight ? "夜间" : "白天",
                          systemImage: isNight ? "moon.fill" : "sun.max.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.16), in: Capsule())
                        .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 16)
        }
    }
}
