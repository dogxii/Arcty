import ArctyRemoteKit
import SwiftUI

/// The agent's logo on a tile, with its state around it — same language as Arcty on the Mac:
/// a green ring chasing round while it works, a breathing amber ring when it waits for you,
/// a blue check when it's done.
struct AgentAvatar: View {
    let agent: String
    var activity: RemoteActivity = .idle
    var size: CGFloat = 40
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var radius: CGFloat { size * 0.27 }

    var body: some View {
        tile
            .overlay { ring }
            .overlay(alignment: .bottomTrailing) {
                if activity == .finished {
                    Image(systemName: "checkmark")
                        .font(.system(size: size * 0.22, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(width: size * 0.42, height: size * 0.42)
                        .background(Theme.finished, in: Circle())
                        .overlay(Circle().stroke(Theme.background, lineWidth: 2))
                        .offset(x: size * 0.12, y: size * 0.12)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.7), value: activity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(AgentInfo.name(agent)), \(activity.label)")
    }

    @ViewBuilder
    private var tile: some View {
        let spec = Self.spec(agent)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [spec.top, spec.bottom], startPoint: .top, endPoint: .bottom))
            if agent.isEmpty {
                Image(systemName: "terminal")
                    .font(.system(size: size * 0.42, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            } else {
                switch spec.style {
                case .full:
                    Image("agent-\(agent)").resizable().scaledToFill()
                case .color(let scale):
                    Image("agent-\(agent)").resizable().scaledToFit().frame(width: size * scale, height: size * scale)
                case .mono(let scale):
                    Image("agent-\(agent)").renderingMode(.template).resizable().scaledToFit()
                        .foregroundStyle(.white).frame(width: size * scale, height: size * scale)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(spec.isLight ? 0 : 0.08), lineWidth: 0.5))
    }

    @ViewBuilder
    private var ring: some View {
        let inset = -max(3, size * 0.09)
        let shape = RoundedRectangle(cornerRadius: radius - inset, style: .continuous)
        switch activity {
        // Reduce Motion: the same rings, still — dashed for working, solid for waiting, so the two
        // stay apart without relying on color.
        case .working:
            ChasingRing(shape: shape, color: Theme.working, lineWidth: max(1.5, size * 0.05), moving: !reduceMotion).padding(inset)
        case .waiting:
            BreathingRing(shape: shape, color: Theme.waiting, lineWidth: max(1.5, size * 0.055), moving: !reduceMotion).padding(inset)
        case .busy:
            shape.stroke(Color.white.opacity(0.25), lineWidth: 1).padding(inset)
        default:
            EmptyView()
        }
    }

    enum Style { case full, color(CGFloat), mono(CGFloat) }
    struct Spec { var top: Color; var bottom: Color; var style: Style; var isLight: Bool }

    static func spec(_ agent: String) -> Spec {
        switch agent {
        case "claude": return Spec(top: Color(hex: "#34322E"), bottom: Color(hex: "#1F1E1C"), style: .color(0.80), isLight: false)
        case "codex": return Spec(top: .white, bottom: Color(hex: "#F1F1F6"), style: .full, isLight: true)
        case "gemini": return Spec(top: Color(hex: "#1E1F24"), bottom: Color(hex: "#131418"), style: .full, isLight: false)
        case "opencode": return Spec(top: Color(hex: "#2A2A2E"), bottom: Color(hex: "#111113"), style: .mono(0.60), isLight: false)
        case "agy": return Spec(top: .white, bottom: Color(hex: "#EDF1F7"), style: .color(0.72), isLight: true)
        case "copilot": return Spec(top: Color(hex: "#2A303A"), bottom: Color(hex: "#0D1117"), style: .mono(0.70), isLight: false)
        case "cursor": return Spec(top: Color(hex: "#2A2A30"), bottom: Color(hex: "#0B0B0D"), style: .mono(0.62), isLight: false)
        case "amp": return Spec(top: .white, bottom: Color(hex: "#F4EFED"), style: .color(0.66), isLight: true)
        default: return Spec(top: Color(hex: "#4A4A52"), bottom: Color(hex: "#2C2C33"), style: .full, isLight: false)
        }
    }
}

private struct ChasingRing<S: Shape>: View {
    let shape: S
    let color: Color
    let lineWidth: CGFloat
    let moving: Bool
    @State private var phase: CGFloat = 0

    var body: some View {
        shape
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: [lineWidth * 5, lineWidth * 3], dashPhase: phase))
            .onAppear {
                guard moving else { return }
                withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { phase = -lineWidth * 16 }
            }
    }
}

private struct BreathingRing<S: Shape>: View {
    let shape: S
    let color: Color
    let lineWidth: CGFloat
    let moving: Bool
    @State private var dim = false

    var body: some View {
        shape
            .stroke(color, lineWidth: lineWidth)
            .opacity(dim ? 0.35 : 1)
            .onAppear {
                guard moving else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
            }
    }
}
