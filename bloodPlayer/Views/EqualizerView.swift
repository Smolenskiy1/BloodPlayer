import SwiftUI

struct EqualizerView: View {
    @Environment(PlayerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                // On/Off Switch
                Toggle(isOn: Binding(
                    get: { store.eqEnabled },
                    set: { store.setEqEnabled($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("10-полосный эквалайзер")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Palette.text)
                        Text("Двойной тап по полосе сбрасывает в 0 dB")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.dim)
                    }
                }
                .tint(Palette.blood)
                .padding(14)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)

                // Presets row
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(EqPreset.allCases) { preset in
                            PillButton(
                                title: preset.displayName,
                                isSelected: store.eqPreset == preset,
                                accent: Palette.blood
                            ) {
                                store.applyEqPreset(preset)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }

                // Frequency Curve Canvas + 10 Vertical Sliders
                ZStack {
                    eqCurveCanvas
                        .padding(.horizontal, 22)
                        .padding(.vertical, 34)
                        .allowsHitTesting(false)

                    HStack(spacing: 4) {
                        ForEach(0..<EqFrequencies.bands.count, id: \.self) { index in
                            eqBandColumn(index: index)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .frame(height: 290)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Palette.surfaceBorder, lineWidth: 1)
                )
                .padding(.horizontal, 16)
                .opacity(store.eqEnabled ? 1.0 : 0.45)

                Spacer()
            }
            .padding(.top, 12)
            .background(Palette.secondaryBackground.ignoresSafeArea())
            .navigationTitle("Эквалайзер")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { dismiss() }
                        .foregroundStyle(Palette.bright)
                }
            }
        }
    }

    private func eqBandColumn(index: Int) -> some View {
        let gain = store.eqBands.indices.contains(index) ? store.eqBands[index] : 0

        return VStack(spacing: 8) {
            Text(String(format: "%+.0f", gain))
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(Palette.dim)

            GeometryReader { geo in
                let height = geo.size.height
                let normalized = CGFloat((gain - EqFrequencies.minGain) / (EqFrequencies.maxGain - EqFrequencies.minGain))
                let knobY = height * (1.0 - normalized)

                ZStack {
                    Capsule()
                        .fill(Color.white.opacity(0.10))
                        .frame(width: 4)

                    // Center 0 dB tick
                    Rectangle()
                        .fill(Color.white.opacity(0.22))
                        .frame(width: 12, height: 1)

                    Circle()
                        .fill(store.eqEnabled ? Palette.bright : Palette.faint)
                        .frame(width: 16, height: 16)
                        .position(x: geo.size.width / 2, y: knobY)
                        .shadow(color: Palette.blood.opacity(0.5), radius: 5)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = 1.0 - min(1.0, max(0.0, value.location.y / max(height, 1)))
                            let newGain = EqFrequencies.minGain + Float(ratio) * (EqFrequencies.maxGain - EqFrequencies.minGain)
                            store.setEqBand(index: index, gain: newGain)
                        }
                )
                .onTapGesture(count: 2) {
                    store.setEqBand(index: index, gain: 0)
                }
            }

            Text(EqFrequencies.labels[index])
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(Palette.faint)
        }
        .frame(maxWidth: .infinity)
    }

    private var eqCurveCanvas: some View {
        let bands = store.eqBands
        return Canvas { context, size in
            guard bands.count == 10 else { return }
            let stepX = size.width / CGFloat(bands.count - 1)

            func point(for idx: Int) -> CGPoint {
                let gain = CGFloat(bands[idx])
                let norm = (gain - CGFloat(EqFrequencies.minGain)) / CGFloat(EqFrequencies.maxGain - EqFrequencies.minGain)
                return CGPoint(x: CGFloat(idx) * stepX, y: size.height * (1.0 - norm))
            }

            var path = Path()
            let first = point(for: 0)
            path.move(to: first)

            for i in 1..<bands.count {
                let prev = point(for: i - 1)
                let curr = point(for: i)
                let midX = (prev.x + curr.x) / 2
                path.addCurve(
                    to: curr,
                    control1: CGPoint(x: midX, y: prev.y),
                    control2: CGPoint(x: midX, y: curr.y)
                )
            }

            context.stroke(
                path,
                with: .linearGradient(
                    Gradient(colors: [Palette.blood, Palette.bright, Palette.blood]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: size.width, y: 0)
                ),
                lineWidth: 2.5
            )
        }
    }
}
