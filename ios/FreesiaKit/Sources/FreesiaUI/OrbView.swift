#if canImport(UIKit)
import SwiftUI

public enum OrbState: Equatable { case idle, listening, processing, done, error }

/// The latest microphone level, 0...1. The orb reads it every frame, so it is
/// deliberately not published: a level change must not redraw the whole screen.
public final class LevelMeter {
    public var level: Double = 0
    public init() {}
}

/// Bloom orb — the living, voice-reactive centrepiece, ported from the desktop's
/// src/renderer/js/orb.js. Layered petal blobs whose outline is a sum of slow sine
/// harmonics; amplitude follows the microphone level.
struct OrbView: View {
    let state: OrbState
    let meter: LevelMeter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = OrbMotion()

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                motion.draw(&context, size: size, now: timeline.date, state: state, target: meter.level, reduceMotion: reduceMotion)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Eased values that carry over from one frame to the next.
private final class OrbMotion {
    struct Seed { let phase: Double; let speed: Double; let lobes: Double; let rot: Double }

    private let seeds: [Seed] = (0..<5).map { i in
        Seed(phase: Double.random(in: 0..<(2 * .pi)), speed: 0.18 + Double(i) * 0.07,
             lobes: [3, 5, 4, 6, 7][i], rot: Double(i) / 5 * 2 * .pi)
    }
    private let born = Date()
    private var last: Date?
    private var level = 0.0
    private var energy = 0.12
    private var clock = 0.0
    private var procMix = 0.0
    private var errorMix = 0.0
    private var lastState = OrbState.idle
    private var ripplesFrom: Date?

    // While processing, each petal layer slowly blends between two petal
    // counts, so the bloom changes shape instead of spinning.
    private func blob(cx: Double, cy: Double, r: Double, seed: Seed, t: Double, amp: Double, morph: Double) -> Path {
        var path = Path()
        let steps = 96
        for i in 0...steps {
            let a = Double(i) / Double(steps) * 2 * .pi
            let tt = t * seed.speed * (1 + energy * 2.2)
            let main = sin(a * seed.lobes + seed.phase + tt)
            let alt = sin(a * (seed.lobes + 2) + seed.phase * 1.7 - tt * 0.6)
            let wob = ((1 - morph) * main + morph * alt) * amp + sin(a * (seed.lobes - 1) - tt * 0.7 + seed.rot) * amp * 0.55
            let rr = r * (1 + wob)
            let point = CGPoint(x: cx + cos(a + seed.rot + t * 0.04) * rr, y: cy + sin(a + seed.rot + t * 0.04) * rr)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }

    private func circle(_ cx: Double, _ cy: Double, _ r: Double) -> Path {
        Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
    }

    func draw(_ context: inout GraphicsContext, size: CGSize, now: Date, state: OrbState, target: Double, reduceMotion: Bool) {
        let dt = min(0.05, max(0, last.map { now.timeIntervalSince($0) } ?? 0.016))
        last = now
        if state == .done && lastState != .done { ripplesFrom = now }
        lastState = state
        let wall = reduceMotion ? 0 : now.timeIntervalSince(born)
        let w = Double(size.width), h = Double(size.height)
        let cx = w / 2, cy = h / 2
        let base = min(w, h) * 0.29
        let palette = Theme.orb

        // Ease everything so state changes glide instead of snapping
        let wanted = state == .listening ? max(0, min(1, target)) : 0
        level += (wanted - level) * min(1, dt * (wanted > level ? 18 : 7))
        procMix += ((state == .processing ? 1 : 0) - procMix) * min(1, dt * 3)
        // Processing: a slow, deep inhale and exhale of the petal amplitude
        let wantEnergy = state == .listening ? 0.35 + level * 1.4 : state == .processing ? 0.55 + 0.3 * sin(wall * 0.9) : 0.12
        energy += (wantEnergy - energy) * min(1, dt * 3)
        errorMix += ((state == .error ? 1 : 0) - errorMix) * min(1, dt * 6)
        if !reduceMotion { clock += dt * (1 - procMix * 0.7) }
        let t = clock

        let breathe = 1 + sin(wall * 1.3) * 0.018 * (1 - level) + sin(wall * 0.9) * 0.03 * procMix
        let r = base * breathe * (1 + level * 0.16) * (1 - procMix * 0.06)
        let amp = 0.018 + energy * 0.085
        let shake = errorMix > 0.02 ? sin(wall * 60) * errorMix * base * 0.04 : 0
        let centre = CGPoint(x: cx, y: cy)

        // Soft outer glow
        let glow = Gradient(stops: [
            .init(color: palette[1].opacity(0.34 + level * 0.25), location: 0),
            .init(color: palette[2].opacity(0.1 + level * 0.12), location: 0.5),
            .init(color: palette[2].opacity(0), location: 1),
        ])
        context.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .radialGradient(glow, center: centre, startRadius: r * 0.4, endRadius: min(r * 2.1, min(w, h) / 2)))

        // Ripples released on "done"
        if let from = ripplesFrom {
            let age = now.timeIntervalSince(from)
            if age > 2 { ripplesFrom = nil }
            for (i, delay) in [0.0, 0.16, 0.32].enumerated() {
                let k = (age - delay) / 1.4
                if k < 0 || k > 1 { continue }
                context.stroke(circle(cx, cy, r * (1 + k * 0.9)), with: .color(palette[[0, 2, 3][i]].opacity((1 - k) * 0.55)),
                               lineWidth: 2 * (1 - k) + 0.5)
            }
        }

        // Petal layers. 'screen' keeps the hues; adding them blew the overlap out to white
        var petals = context
        petals.translateBy(x: shake, y: 0)
        petals.blendMode = .screen
        for (i, seed) in seeds.enumerated() {
            let col = palette[i % palette.count]
            let col2 = palette[(i + 1) % palette.count]
            let off = r * 0.12 * (1 + level)
            let ox = cx + cos(t * 0.3 + seed.rot) * off
            let oy = cy + sin(t * 0.26 + seed.rot) * off
            let fill = Gradient(stops: [
                .init(color: col.opacity(min(1, 0.5 + level * 0.25)), location: 0),
                .init(color: col2.opacity(0.36), location: 0.6),
                .init(color: col2.opacity(0.04), location: 1),
            ])
            let morph = procMix * (0.5 + 0.5 * sin(wall * 0.55 + seed.phase))
            petals.fill(blob(cx: ox, cy: oy, r: r * (0.92 - Double(i) * 0.035), seed: seed, t: t, amp: amp, morph: morph),
                        with: .radialGradient(fill, center: CGPoint(x: ox - r * 0.2, y: oy - r * 0.24), startRadius: r * 0.05, endRadius: r * 1.2))
        }

        // Glassy core: darkens the centre slightly so icons read, plus a highlight
        var glass = context
        glass.translateBy(x: shake, y: 0)
        let core = Gradient(colors: [Color(.sRGB, red: 12 / 255, green: 10 / 255, blue: 20 / 255, opacity: 0.34 + procMix * 0.18),
                                     Color(.sRGB, red: 12 / 255, green: 10 / 255, blue: 20 / 255, opacity: 0)])
        glass.fill(circle(cx, cy, r * 0.85), with: .radialGradient(core, center: centre, startRadius: 0, endRadius: r * 0.85))
        let shine = Gradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0)])
        glass.fill(circle(cx, cy, r * 0.95),
                   with: .radialGradient(shine, center: CGPoint(x: cx - r * 0.35, y: cy - r * 0.45), startRadius: 0, endRadius: r * 0.7))
        if errorMix > 0.02 {
            glass.fill(circle(cx, cy, r * 0.98), with: .color(Color(.sRGB, red: 1, green: 90 / 255, blue: 105 / 255, opacity: errorMix * 0.35)))
        }
    }
}
#endif
