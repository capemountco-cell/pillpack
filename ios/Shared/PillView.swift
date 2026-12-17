import SwiftUI

/// A friendly illustration of a medication: its shape and colours, or a form icon for
/// liquids, inhalers and so on. Decorative; the medication name is always shown beside it.
struct PillView: View {
    var form: MedicationForm
    var shape: PillShape
    var colorHex: String
    var secondaryHex: String? = nil
    var size: CGFloat = 44

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(Color(hexString: colorHex).opacity(0.22))
            if form.isPill {
                pill.frame(width: size * 0.72, height: size * 0.72)
            } else {
                Image(systemName: formSymbol)
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(Color(hexString: colorHex).blended(with: .black, amount: 0.35))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var main: Color { Color(hexString: colorHex) }
    private var second: Color { secondaryHex.map(Color.init(hexString:)) ?? main }
    private var stroke: Color { main.blended(with: .black, amount: 0.3) }

    @ViewBuilder private var pill: some View {
        switch form == .capsule || form == .softgel ? PillShape.capsule : shape {
        case .round:
            Circle().fill(main).overlay(Circle().strokeBorder(stroke, lineWidth: 1.5))
                .overlay(Rectangle().fill(stroke.opacity(0.5)).frame(width: 1.5).padding(.vertical, size * 0.12))
        case .oval:
            Ellipse().fill(main).overlay(Ellipse().strokeBorder(stroke, lineWidth: 1.5)).scaleEffect(x: 1, y: 0.7)
        case .oblong:
            Capsule().fill(main).overlay(Capsule().strokeBorder(stroke, lineWidth: 1.5)).scaleEffect(x: 1, y: 0.5)
                .rotationEffect(.degrees(-30))
        case .capsule:
            HStack(spacing: 0) {
                UnevenRoundedRectangle(topLeadingRadius: 99, bottomLeadingRadius: 99).fill(main)
                UnevenRoundedRectangle(bottomTrailingRadius: 99, topTrailingRadius: 99).fill(second)
            }
            .overlay(Capsule().strokeBorder(stroke, lineWidth: 1.5))
            .scaleEffect(x: 1, y: 0.48)
            .rotationEffect(.degrees(-35))
        case .diamond:
            RoundedRectangle(cornerRadius: 4).fill(main).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(stroke, lineWidth: 1.5))
                .rotationEffect(.degrees(45)).scaleEffect(0.75)
        case .square:
            RoundedRectangle(cornerRadius: 6).fill(main).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(stroke, lineWidth: 1.5)).scaleEffect(0.85)
        case .triangle:
            Triangle().fill(main).overlay(Triangle().stroke(stroke, lineWidth: 1.5))
        case .hexagon:
            Hexagon().fill(main).overlay(Hexagon().stroke(stroke, lineWidth: 1.5))
        }
    }

    private var formSymbol: String {
        switch form {
        case .liquid: return "drop.fill"
        case .injection: return "syringe.fill"
        case .inhaler: return "lungs.fill"
        case .patch: return "bandage.fill"
        case .topical: return "hand.raised.fill"
        case .drops: return "eyedropper"
        case .spray: return "humidity.fill"
        case .powder: return "takeoutbag.and.cup.and.straw.fill"
        default: return "pills.fill"
        }
    }
}

private struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY + r.height * 0.08))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - r.height * 0.1))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - r.height * 0.1))
        p.closeSubpath()
        return p
    }
}

private struct Hexagon: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        for i in 0..<6 {
            let a = CGFloat(i) * .pi / 3
            let pt = CGPoint(x: r.midX + r.width / 2 * cos(a), y: r.midY + r.height / 2 * sin(a))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

extension Color {
    /// Simple sRGB blend (named to avoid clashing with iOS 18 Color.mix).
    func blended(with other: Color, amount: Double) -> Color {
        #if canImport(UIKit)
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        UIColor(self).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        UIColor(other).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let t = CGFloat(max(0, min(1, amount)))
        return Color(.sRGB, red: Double(r1 + (r2 - r1) * t), green: Double(g1 + (g2 - g1) * t),
                     blue: Double(b1 + (b2 - b1) * t), opacity: Double(a1 + (a2 - a1) * t))
        #else
        return self
        #endif
    }
}
