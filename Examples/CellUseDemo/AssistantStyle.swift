import SwiftUI

/// The parts that the ChatGPT and Muse screens share, so that they stay the same.
enum AssistantStyle {
    static let ink = Color(red: 0.09, green: 0.16, blue: 0.26)
    static let blue = Color(red: 0.14, green: 0.35, blue: 0.88)
}

extension View {
    /// The large button at the bottom.
    func assistantPrimary() -> some View {
        foregroundStyle(.white)
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: 340, minHeight: 54)
            .background {
                Capsule().fill(LinearGradient(colors: [Color(red: 0.08, green: 0.46, blue: 0.96), AssistantStyle.blue],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.65), lineWidth: 1))
                    .background(Capsule().fill(.white.opacity(0.36)).padding(-6))
                    .shadow(color: AssistantStyle.blue.opacity(0.12), radius: 10, y: 5)
            }
            .contentShape(Capsule())
    }

    /// Pause, Resume and Stop.
    func assistantControl() -> some View {
        font(.subheadline.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
    }

    func settingsBackground() -> some View {
        scrollContentBackground(.hidden)
            .background {
                LinearGradient(colors: [.blue.opacity(0.11), .clear], startPoint: .top, endPoint: .center)
                    .background(Color(uiColor: .systemGroupedBackground))
                    .ignoresSafeArea()
            }
    }
}

struct SettingLabel: View {
    let title: String
    let icon: String
    let color: Color
    var disclosure = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            Text(title).foregroundStyle(.primary)
            Spacer(minLength: 0)
            if disclosure {
                Image(systemName: "chevron.right")
                    .font(.footnote.bold())
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

/// Reads only the existing capture meter. The session owns the microphone.
struct SkyListeningWave: View {
    let sample: () -> UInt64
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var motion = SharingWaveMotion()

    var body: some View {
        let animate = !reduceMotion && phase == .active
        SkyWaveArt(motion: motion)
        .frame(maxWidth: 310)
        .frame(height: verticalSizeClass == .compact ? 44 : 68)
        .accessibilityHidden(true)
        .task(id: animate) {
            guard animate else { motion = SharingWaveMotion(); return }
            while !Task.isCancelled {
                motion.advance(sample())
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            }
        }
    }
}

/// A mirrored LED meter. Quantize only the display, keeping the microphone's
/// fast attack and soft release intact. Each color layer is drawn in one pass.
struct SkyWaveArt: View {
    let motion: SharingWaveMotion

    var body: some View {
        Canvas { context, size in
            let mid = size.height / 2
            let columns = 51
            let pitch = size.width / CGFloat(columns)
            let rows = mid < 28 ? 6 : 9
            let spacing = mid / CGFloat(rows + 1)
            let height = spacing * 0.69
            let width = pitch * 0.69
            let cyan = Color(red: 0, green: 0.76, blue: 0.96)
            let blue = Color(red: 0, green: 0.28, blue: 1)
            let violet = Color(red: 0.55, green: 0.18, blue: 1)
            let end = CGPoint(x: size.width, y: 0)
            var dots = Path(), core = Path(), bars = Path(), peaks = Path()

            for i in 0..<columns {
                let u = CGFloat(i) / CGFloat(columns - 1)
                let x = pitch * (CGFloat(i) + 0.5)
                let a = abs(motion.offset(at: u, direction: 1))
                let b = abs(motion.offset(at: u, direction: -1))
                let envelope = sin(.pi * u)
                let ripple = abs(sin(CGFloat(i) * 2.42 + 3 * (a - b)))
                let amplitude = 0.59 * a + 0.33 * b + envelope * (0.24 + 0.27 * ripple)
                let drive = 0.18 + 0.82 * motion.level
                let count = min(rows, Int((CGFloat(rows) * amplitude * drive).rounded()))
                if count == 0 {
                    dots.addEllipse(in: CGRect(x: x - height / 2, y: mid - height / 2,
                                               width: height, height: height))
                    continue
                }
                for j in -count...count {
                    let y = mid + CGFloat(j) * spacing
                    let rect = CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
                    let radius = CGSize(width: 0.55, height: 0.55)
                    if j == 0 {
                        core.addRoundedRect(in: rect, cornerSize: radius)
                    } else if abs(j) == count && count > 1 {
                        peaks.addRoundedRect(in: rect, cornerSize: radius)
                    } else {
                        bars.addRoundedRect(in: rect, cornerSize: radius)
                    }
                }
            }
            var glow = context
            glow.translateBy(x: end.x / 2, y: mid)
            glow.scaleBy(x: end.x / 2, y: mid)
            glow.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)), with: .radialGradient(
                Gradient(colors: [cyan.opacity(0.12 + 0.14 * motion.level), .clear]),
                center: .zero, startRadius: 0, endRadius: 1))
            let spectrum = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [cyan, cyan, blue, violet, violet]), startPoint: .zero, endPoint: end)
            context.opacity = 0.52
            context.fill(dots, with: spectrum)
            context.opacity = 1
            context.fill(bars, with: spectrum)
            context.fill(core, with: .linearGradient(
                Gradient(colors: [cyan, Color(red: 0.04, green: 0.17, blue: 0.82), violet]),
                startPoint: .zero, endPoint: end))
            context.fill(peaks, with: .linearGradient(
                Gradient(colors: [cyan, Color(red: 0.02, green: 0.86, blue: 1), Color(red: 0.69, green: 0.46, blue: 1)]),
                startPoint: .zero, endPoint: end))
        }
        .opacity(0.68)
    }
}
