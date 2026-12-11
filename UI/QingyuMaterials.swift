import SwiftUI

enum QingyuPalette {
    static let jade = Color(red: 0.10, green: 0.60, blue: 0.55)
    static let seaGlass = Color(red: 0.49, green: 0.91, blue: 0.80)
    static let indigo = Color(red: 0.38, green: 0.45, blue: 0.81)

    static func accent(dark: Bool) -> Color {
        dark ? seaGlass : Color(red: 0.07, green: 0.38, blue: 0.34)
    }

    static func ground(dark: Bool) -> Color {
        dark
            ? Color(red: 0.055, green: 0.10, blue: 0.16)
            : Color(red: 0.92, green: 0.96, blue: 0.96)
    }

    static func surface(dark: Bool) -> Color {
        dark
            ? Color(red: 0.10, green: 0.16, blue: 0.22)
            : Color(red: 0.97, green: 0.99, blue: 0.99)
    }
}

struct QingyuBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let dark = scheme == .dark
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                QingyuPalette.ground(dark: dark)
                if !reduceTransparency {
                    LinearGradient(
                        colors: [
                            QingyuPalette.seaGlass.opacity(dark ? 0.13 : 0.30),
                            .clear,
                            QingyuPalette.indigo.opacity(dark ? 0.20 : 0.16)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    QingyuContours()
                        .frame(width: size.width * 0.94, height: size.height * 1.45)
                        .rotationEffect(.degrees(-24))
                        .position(x: size.width * 0.02, y: size.height * 0.40)
                        .blur(radius: 21)
                        .opacity(dark ? 0.58 : 0.55)

                    QingyuContours()
                        .frame(width: size.width * 0.88, height: size.height * 1.24)
                        .rotationEffect(.degrees(154))
                        .position(x: size.width * 1.13, y: size.height * 0.80)
                        .blur(radius: 45)
                        .opacity(dark ? 0.46 : 0.31)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct QingyuBrandMark: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.33, blue: 0.34),
                    Color(red: 0.08, green: 0.16, blue: 0.27)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            QingyuContours()
                .scaleEffect(1.18)
                .rotationEffect(.degrees(-26))
                .offset(x: 1, y: 1)
        }
        .frame(width: 46, height: 46)
        .clipShape(.rect(cornerRadius: 15))
        .overlay {
            RoundedRectangle(cornerRadius: 15)
                .strokeBorder(QingyuPalette.seaGlass.opacity(0.45))
        }
        .accessibilityHidden(true)
    }
}

struct QingyuStorageArt: View {
    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                RadialGradient(
                    colors: [
                        QingyuPalette.jade.opacity(0.35),
                        QingyuPalette.indigo.opacity(0.22),
                        .clear
                    ],
                    center: UnitPoint(x: 0.76, y: 0.42),
                    startRadius: 10,
                    endRadius: size.width * 0.47
                )

                QingyuContours()
                    .frame(width: size.width * 0.68, height: size.height * 1.52)
                    .rotationEffect(.degrees(-22))
                    .position(x: size.width * 0.79, y: size.height * 0.45)

                QingyuContours()
                    .frame(width: size.width * 0.18, height: size.height * 0.32)
                    .rotationEffect(.degrees(-22))
                    .position(x: size.width * 0.54, y: size.height * 0.76)
                    .opacity(0.37)

                LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.05, green: 0.12, blue: 0.19), location: 0),
                        .init(color: Color(red: 0.05, green: 0.12, blue: 0.19).opacity(0.84), location: 0.37),
                        .init(color: .clear, location: 0.69)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct QingyuWake: View {
    let tint: Color

    var body: some View {
        Canvas { context, size in
            for offset in 0..<7 {
                let expansion = CGFloat(offset) * 0.105 + 0.47
                let line = contour(
                    at: CGPoint(x: size.width * 0.72, y: size.height * 1.28),
                    width: size.width * expansion,
                    height: size.height * expansion,
                    phase: 0.41
                )
                let opacity = 0.23 - Double(offset) * 0.025
                context.stroke(line, with: .color(tint.opacity(opacity)), lineWidth: 1)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct QingyuContours: View {
    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width * 0.50, y: size.height * 0.50)
            let radiusX = size.width * 0.44
            let radiusY = size.height * 0.30
            let upper = CGPoint(x: size.width * 0.18, y: size.height * 0.28)
            let lower = CGPoint(x: size.width * 0.75, y: size.height * 0.78)

            for line in 0..<8 {
                let expansion = 0.68 + CGFloat(line) * 0.105
                let ripple = contour(
                    at: center,
                    width: radiusX * expansion,
                    height: radiusY * expansion,
                    phase: 0.41
                )
                let opacity = 0.43 - Double(line) * 0.041
                context.stroke(
                    ripple,
                    with: .linearGradient(
                        Gradient(colors: [
                            QingyuPalette.seaGlass.opacity(opacity),
                            QingyuPalette.indigo.opacity(opacity * 0.74)
                        ]),
                        startPoint: upper,
                        endPoint: lower
                    ),
                    lineWidth: 0.9
                )
            }

            let layers: [(scale: CGFloat, light: Color, shadow: Color)] = [
                (0.66, QingyuPalette.jade.opacity(0.70), QingyuPalette.indigo.opacity(0.66)),
                (0.57, QingyuPalette.seaGlass.opacity(0.84), QingyuPalette.jade.opacity(0.46)),
                (0.45, QingyuPalette.seaGlass.opacity(0.80), QingyuPalette.indigo.opacity(0.58)),
                (0.32, Color(red: 0.73, green: 0.96, blue: 0.82), QingyuPalette.jade.opacity(0.75)),
                (0.21, QingyuPalette.seaGlass.opacity(0.91), QingyuPalette.indigo.opacity(0.43))
            ]
            for (index, layer) in layers.enumerated() {
                let lift = CGFloat(index) * size.height * 0.012
                let island = contour(
                    at: CGPoint(x: center.x - lift, y: center.y - lift),
                    width: radiusX * layer.scale,
                    height: radiusY * layer.scale,
                    phase: 0.41
                )
                context.fill(
                    island,
                    with: .linearGradient(
                        Gradient(colors: [layer.light, layer.shadow]),
                        startPoint: upper,
                        endPoint: lower
                    )
                )
                context.stroke(
                    island,
                    with: .color(QingyuPalette.seaGlass.opacity(0.36)),
                    lineWidth: 0.7
                )
            }
        }
    }
}

private func contour(at center: CGPoint, width: CGFloat, height: CGFloat, phase: CGFloat) -> Path {
    let steps = 96
    return Path { path in
        for step in 0..<steps {
            let angle = 2 * CGFloat.pi * CGFloat(step) / CGFloat(steps)
            let radius = 1 + 0.16 * sin(3 * angle + phase) + 0.10 * cos(2 * angle - phase)
                + 0.055 * sin(5 * angle + 0.7)
            let point = CGPoint(
                x: center.x + (cos(angle) + 0.30 * sin(angle)) * width * radius,
                y: center.y + (sin(angle) - 0.19 * cos(angle)) * height * radius
            )
            if step == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        path.closeSubpath()
    }
}

struct QingyuGlass: ViewModifier {
    var cornerRadius: CGFloat
    var tint: Color = .clear
    var interactive = false
    var clear = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        glass(content)
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(.white.opacity(scheme == .dark ? 0.15 : 0.53))
                    .allowsHitTesting(false)
            }
    }

    @ViewBuilder
    private func glass(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        if reduceTransparency {
            content.background(QingyuPalette.surface(dark: scheme == .dark), in: shape)
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                let material = clear ? Glass.clear : Glass.regular
                content.glassEffect(material.tint(tint).interactive(interactive && !reduceMotion), in: shape)
            } else {
                content.background(.regularMaterial, in: shape)
            }
            #else
            content.background(.regularMaterial, in: shape)
            #endif
        }
    }
}

struct QingyuReadingSurface: ViewModifier {
    var cornerRadius: CGFloat
    var tint: Color = .clear

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        content
            .background {
                shape.fill(
                    QingyuPalette.surface(dark: dark)
                        .opacity(reduceTransparency ? 1 : (dark ? 0.78 : 0.65))
                )
                shape.fill(tint.opacity(dark ? 0.13 : 0.07))
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(dark ? .white.opacity(0.13) : .white.opacity(0.74))
                    .allowsHitTesting(false)
            }
    }
}
