import SwiftUI

enum Steel {
    static let ink = Color(red: 0.031, green: 0.044, blue: 0.064)
    static let panel = Color(red: 0.067, green: 0.087, blue: 0.118)
    static let raised = Color(red: 0.112, green: 0.137, blue: 0.171)
    static let ivory = Color(red: 0.975, green: 0.949, blue: 0.888)
    static let silver = Color(red: 0.722, green: 0.76, blue: 0.821)
    static let line = Color.white.opacity(0.13)
    static let ruby = Color(red: 0.674, green: 0.102, blue: 0.164)
    static let scarlet = Color(red: 1, green: 0.405, blue: 0.419)
    static let gold = Color(red: 0.895, green: 0.776, blue: 0.572)
}

/// Vector mountains, a distant clock tower and small glints of light, drawn entirely on-device.
struct NightSky: View {
    var centerMoon = false

    var body: some View {
        ZStack {
            LinearGradient(stops: [
                .init(color: Steel.ink, location: 0),
                .init(color: Color(red: 0.128, green: 0.172, blue: 0.234), location: 0.40),
                .init(color: Color(red: 0.465, green: 0.291, blue: 0.303), location: 0.67),
                .init(color: Steel.panel, location: 1)
            ], startPoint: .top, endPoint: .bottom)

            Canvas { context, size in
                let scene = Vista(size, center: centerMoon)
                guard scene.unit > 0 else { return }
                scene.stars(&context)
                scene.moon(&context)
                scene.mountains(&context)
                scene.towers(&context)
                scene.city(&context)
            }
            LinearGradient(colors: [.clear, Steel.ink.opacity(0.88)], startPoint: .center, endPoint: .bottom)
        }
        .accessibilityHidden(true)
    }
}

private struct Vista {
    let w: CGFloat
    let h: CGFloat
    let unit: CGFloat
    let cx: CGFloat
    let cy: CGFloat
    let radius: CGFloat

    init(_ size: CGSize, center: Bool) {
        w = size.width
        h = size.height
        unit = min(size.width, size.height)
        cx = size.width * (center ? 0.5 : 0.66)
        cy = size.height * (center ? 0.30 : 0.38)
        radius = min(size.width, size.height) * 0.155
    }

    func stars(_ context: inout GraphicsContext) {
        for i in 0 ..< 86 {
            let seedX: Int = (i * 617 + 137) % 1181
            let x = CGFloat(seedX) / 1181 * w
            let seedY: Int = (i * 107 + i * i * 13 + 91) % 601
            let y = CGFloat(seedY) / 1000 * h
            let dot: CGFloat = i % 9 == 0 ? 1.7 : 0.9
            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: dot, height: dot)),
                         with: .color(Steel.ivory.opacity(0.52)))
        }
    }

    func moon(_ context: inout GraphicsContext) {
        let moon = CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
        let glow = Gradient(colors: [Steel.scarlet.opacity(0.36), .clear])
        context.fill(Path(ellipseIn: moon.insetBy(dx: -radius * 1.8, dy: -radius * 1.8)),
                     with: .radialGradient(glow, center: CGPoint(x: cx, y: cy),
                                           startRadius: 0, endRadius: radius * 2.8))
        let disk = Gradient(colors: [Color(red: 0.91, green: 0.73, blue: 0.61),
                                     Color(red: 0.73, green: 0.274, blue: 0.258)])
        context.fill(Path(ellipseIn: moon),
                     with: .linearGradient(disk, startPoint: CGPoint(x: cx, y: moon.minY),
                                           endPoint: CGPoint(x: cx, y: moon.maxY)))
        for d in [radius * 0.09, radius * 0.15, radius * 0.72] {
            context.stroke(Path(ellipseIn: moon.insetBy(dx: -d, dy: -d)),
                           with: .color(Steel.ivory.opacity(0.24)), lineWidth: 0.55)
        }
        for i in 0 ..< 11 {
            let x = cx - radius * CGFloat(i % 4 + 2) * 0.65
            let y = cy - radius * 0.8 + CGFloat(i * i % 13) * radius * 0.18
            let rect = CGRect(x: x, y: y, width: radius * CGFloat((i * 3) % 6 + 1), height: 0.6)
            context.fill(Path(rect), with: .color(Steel.ivory.opacity(0.28)))
        }
    }

    func mountains(_ context: inout GraphicsContext) {
        for layer in 0 ..< 4 {
            var ridge = Path()
            ridge.move(to: CGPoint(x: 0, y: h))
            for n in 0 ... 34 {
                let x = CGFloat(n) / 34 * w
                let seed: Int = (n * n * 43 + n * 71 + 47 * layer) % 89
                let noise = CGFloat(seed) / 89
                let wave = sin(CGFloat(n + layer * 3) * 0.39) * 0.052
                let depth = 0.53 + 0.086 * CGFloat(layer)
                ridge.addLine(to: CGPoint(x: x, y: (depth + noise * 0.108 + wave) * h))
            }
            ridge.addLine(to: CGPoint(x: w, y: h))
            ridge.closeSubpath()
            context.fill(ridge, with: .color(Steel.ink.opacity(0.26 + Double(layer) * 0.16)))
        }
    }

    func towers(_ context: inout GraphicsContext) {
        let anchor = cx - radius * 0.31
        let towerWidth = unit * 0.051
        let tip = cy - radius * 0.18
        for i in -2 ... 2 {
            let x = anchor + CGFloat(i) * towerWidth
            let y = tip + CGFloat(abs(i)) * radius * 0.86
            let half = towerWidth * (i == 0 ? 0.46 : 0.33)
            var tower = Path()
            tower.move(to: CGPoint(x: x - half, y: h * 0.83))
            tower.addLine(to: CGPoint(x: x - half, y: y + half * 3.6))
            tower.addLine(to: CGPoint(x: x - half * 1.28, y: y + half * 3.6))
            tower.addLine(to: CGPoint(x: x, y: y))
            tower.addLine(to: CGPoint(x: x + half * 1.28, y: y + half * 3.6))
            tower.addLine(to: CGPoint(x: x + half, y: y + half * 3.6))
            tower.addLine(to: CGPoint(x: x + half, y: h * 0.83))
            tower.closeSubpath()
            context.fill(tower, with: .color(Steel.ink.opacity(0.89)))
            let clock = CGRect(x: x - half * 0.53, y: y + half * 4.3, width: half * 1.06, height: half * 1.06)
            context.stroke(Path(ellipseIn: clock), with: .color(Steel.gold.opacity(0.9)), lineWidth: 1)
            for j in 0 ..< 4 {
                let delta = CGFloat(j % 2) * half * 0.71
                let light = CGRect(x: x - half * 0.47 + delta,
                                   y: y + half * CGFloat(6 + j / 2), width: half * 0.24, height: half * 0.44)
                context.fill(Path(light), with: .color(Steel.gold.opacity(0.58)))
            }
        }
    }

    func city(_ context: inout GraphicsContext) {
        for n in 0 ..< 38 {
            let x = CGFloat((n * 113 + 17) % 457) / 457 * w
            let height = CGFloat((n * 199 + 911) % 41) / 260 * h
            let block = CGRect(x: x, y: h * 0.80 - height, width: w * 0.065, height: h * 0.43)
            context.fill(Path(block), with: .color(Steel.ink.opacity(0.67)))
        }
    }

}

/// Six steel feathers around a crimson needle. Shared by the title page and loading screen.
struct Crest: View {
    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height)
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: s / 100, y: s / 100)
            context.stroke(Path(ellipseIn: CGRect(x: -38, y: -38, width: 76, height: 76)),
                           with: .color(Steel.gold.opacity(0.62)), lineWidth: 0.9)
            for side: CGFloat in [-1, 1] {
                var wing = context
                wing.scaleBy(x: side, y: 1)
                for number in 0 ..< 3 {
                    let i = CGFloat(number)
                    var blade = Path()
                    blade.move(to: CGPoint(x: 4, y: -7 + 9 * i))
                    blade.addLine(to: CGPoint(x: 49 - i * 7, y: -32 + i * 15))
                    blade.addLine(to: CGPoint(x: 35 - 4 * i, y: -13 + i * 12))
                    blade.addLine(to: CGPoint(x: 4, y: 2 + 9 * i))
                    blade.closeSubpath()
                    wing.fill(blade, with: .color(number == 0 ? Steel.ivory : Steel.gold))
                }
            }
            var needle = Path()
            needle.move(to: CGPoint(x: 0, y: -47))
            needle.addLine(to: CGPoint(x: 4, y: -10))
            needle.addLine(to: CGPoint(x: 0, y: 48))
            needle.addLine(to: CGPoint(x: -4, y: -10))
            needle.closeSubpath()
            context.fill(needle, with: .color(Steel.scarlet))
        }
        .accessibilityHidden(true)
    }
}

struct PanelSurface: ViewModifier {
    var active = false
    var radius: CGFloat = 12

    func body(content: Content) -> some View {
        content.background(active ? Steel.ruby.opacity(0.42) : Steel.panel.opacity(0.94),
                           in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(active ? Steel.scarlet : Steel.line, lineWidth: 1)
            )
    }
}

struct Eyebrow: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .tracking(1.4)
            .foregroundColor(Steel.gold)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

struct ToolButton: View {
    let icon: String
    let label: String
    var active: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(active ? Steel.scarlet : Steel.ivory)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct RowAction: View {
    let title: String
    let icon: String
    var primary = false
    var detail: String?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(primary ? .white : Steel.gold)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 17, weight: .medium))
                    if let detail {
                        Text(detail).font(.caption).lineLimit(2)
                            .foregroundColor(primary ? Color.white.opacity(0.88) : Steel.silver)
                    }
                }
                Spacer(minLength: 5)
                Image(systemName: "chevron.right").font(.footnote.weight(.medium)).opacity(0.70)
            }
            .foregroundColor(Steel.ivory)
            .padding(.vertical, 9).padding(.horizontal, 17)
            .frame(minHeight: primary ? 56 : 48)
            .background(primary ? Steel.ruby : Steel.panel.opacity(0.90),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Steel.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ValueButton: View {
    let title: String
    let icon: String
    var primary = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 15, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: 46)
                .foregroundColor(Steel.ivory)
                .background(primary ? Steel.ruby : Steel.raised, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
