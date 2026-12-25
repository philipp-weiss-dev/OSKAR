#if os(macOS)
import Foundation
import Metal
import QuartzCore
import simd

/// Zeichnet den fliegenden Schwarm als weiche Punkte mit Transparenz (vormultipliziert, für ein durchsichtiges Fenster).
final class SwarmOverlayRenderer {
    /// Ein weicher Punkt oder Ring. Speicheraufbau wie `Dot` im Shader.
    struct Dot {
        var center: SIMD2<Float>
        var radius: Float
        /// 0 = Glühen, 1 = Punkt, 2 = Ring, 3 = Lichtspur, 4 = weiche Druckwelle
        var kind: Float
        var color: SIMD4<Float>
        /// x: 0 = deckt ab, 1 = leuchtet nur (addiert); y, z: bei der Lichtspur halbe Länge samt Richtung
        var extra: SIMD4<Float> = .zero
    }

    static let shared = SwarmOverlayRenderer()
    static let format = MTLPixelFormat.bgra8Unorm

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Dot { float2 center; float radius; float kind; float4 color; float4 extra; };
    struct Out { float4 pos [[position]]; float2 uv; float kind [[flat]]; float4 color [[flat]]; float light [[flat]]; };
    vertex Out dotVertex(uint v [[vertex_id]], uint i [[instance_id]], constant Dot *dots [[buffer(0)]], constant float2 &size [[buffer(1)]]) {
        float2 c = float2(v & 1, v >> 1) * 2 - 1;
        Dot d = dots[i];
        float2 q = c * d.radius;
        if (d.kind > 2.5 && d.kind < 3.5) {
            float len = length(d.extra.yz); float2 dir = len > 0.01 ? d.extra.yz / len : float2(1, 0);
            q = dir * c.x * (d.radius + len) + float2(-dir.y, dir.x) * c.y * d.radius;
        }
        float2 p = (d.center + q) / size * 2 - 1;
        Out o; o.pos = float4(p.x, -p.y, 0, 1); o.uv = c; o.kind = d.kind; o.color = d.color; o.light = d.extra.x; return o;
    }
    fragment float4 dotFragment(Out in [[stage_in]]) {
        float r = length(in.uv);
        float a;
        if (in.kind < 0.5) { float k = saturate(1 - r); a = k * k * (3 - 2 * k); }
        else if (in.kind < 1.5) { a = 1 - smoothstep(0.55, 1.0, r); }
        else if (in.kind > 2.5 && in.kind < 3.5) {
            // Zum Kopf hin (rechts) hell, nach hinten auslaufend
            float side = saturate(1 - abs(in.uv.y)), ahead = saturate((in.uv.x + 1) * 0.5), tip = saturate((1 - abs(in.uv.x)) * 5);
            a = side * side * (3 - 2 * side) * (0.12 + 0.88 * ahead * ahead) * tip;
        }
        else if (in.kind > 3.5) { float k = (r - 0.78) / (r > 0.78 ? 0.09 : 0.13); a = exp(-k * k) * saturate((1 - r) * 8); }
        else { a = smoothstep(0.72, 0.86, r) * (1 - smoothstep(0.86, 1.0, r)); }
        a *= in.color.a;
        return float4(in.color.rgb * a, a * (1 - in.light));
    }
    """

    private init?() {
        // Shader zur Laufzeit übersetzen: braucht beim Bauen keine Metal-Werkzeuge
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.source, options: nil) else { return nil }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "dotVertex")
        d.fragmentFunction = library.makeFunction(name: "dotFragment")
        let a = d.colorAttachments[0]!
        a.pixelFormat = Self.format
        a.isBlendingEnabled = true
        a.sourceRGBBlendFactor = .one
        a.sourceAlphaBlendFactor = .one
        a.destinationRGBBlendFactor = .oneMinusSourceAlpha
        a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: d) else { return nil }
        self.device = device; self.queue = queue; self.pipeline = pipeline
    }

    /// `size`: Größe der Fläche in Punkten, passend zu den Koordinaten der Punkte.
    func draw(_ dots: [Dot], size: SIMD2<Float>, into texture: MTLTexture, present drawable: CAMetalDrawable? = nil, wait: Bool = false) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = queue.makeCommandBuffer(), let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        if !dots.isEmpty, let data = device.makeBuffer(bytes: dots, length: MemoryLayout<Dot>.stride * dots.count) {
            var size = size
            enc.setRenderPipelineState(pipeline)
            enc.setVertexBuffer(data, offset: 0, index: 0)
            enc.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: dots.count)
        }
        enc.endEncoding()
        if let drawable { buffer.present(drawable) }
        buffer.commit()
        if wait { buffer.waitUntilCompleted() }
    }
}

/// Baut aus Flugbahn und Schwarm-Engine die sichtbaren Punkte.
struct SwarmOverlayBody {
    let engine = SwarmEngine(count: 220)
    private(set) var jelly = SwarmJelly()
    private var stretch = 0.0
    /// Der Körper rollt in Flugrichtung und trudelt danach aus.
    private var roll = SIMD2<Double>.zero, rollSpeed = SIMD2<Double>.zero

    mutating func step(dt: Double, pilot: SwarmPilot, mode: SwarmMode, level: Float) {
        engine.step(dt: dt, mode: mode, level: level)
        stretch += (min(1, simd_length(pilot.velocity) / 2500) - stretch) * (1 - exp(-dt * 22))
        jelly.step(dt: dt, head: pilot.position + pilot.drift, speed: simd_length(pilot.velocity), radius: pilot.radius, still: pilot.still)
        guard !pilot.still else { return }
        var spin = pilot.velocity / 110
        let s = simd_length(spin)
        if s > 8 { spin *= 8 / s }
        // Kommt schnell in Schwung, verliert ihn langsam
        rollSpeed += (spin - rollSpeed) * (1 - exp(-dt * (s > simd_length(rollSpeed) ? 14 : 3.2)))
        roll += rollSpeed * dt
        roll = SIMD2(remainder(roll.x, 2 * .pi), remainder(roll.y, 2 * .pi))
    }

    /// Punkte in globalen Bildschirmkoordinaten.
    func dots(pilot: SwarmPilot, color c: Persona.RGB, alpha: Float, scale: Double = 1) -> [SwarmOverlayRenderer.Dot] {
        func rgba(_ c: Persona.RGB, _ a: Float) -> SIMD4<Float> { SIMD4(Float(c.r), Float(c.g), Float(c.b), a * alpha) }
        let r = pilot.radius * scale
        let deep = c.mix(Persona.RGB(r: 0.01, g: 0.02, b: 0.1), 0.55), bright = c.mix(.white, 0.78)
        func place(_ p: SIMD2<Double>) -> SIMD2<Float> { SIMD2(Float(p.x), Float(p.y)) }

        var out: [SwarmOverlayRenderer.Dot] = []
        out.reserveCapacity(engine.particles.count * 2 + 12)
        // Dunkler Hof: Auf weißen Fenstern gäbe es sonst nichts, wogegen Licht leuchten kann
        for (back, a) in [(0.8, 0.2), (0.4, 0.3), (0.0, 0.48)] where back == 0 || stretch > 0.05 {
            out.append(.init(center: place(jelly.point(back)), radius: Float(r * 2.3), kind: 0,
                             color: rgba(deep, Float(a * (back == 0 ? 1 : stretch)))))
        }
        out.append(.init(center: place(jelly.head), radius: Float(r * 1.5), kind: 0, color: rgba(c, 0.5), extra: SIMD4(0.35, 0, 0, 0)))

        let camera = engine.cameraAngles
        let yaw = camera.yaw - Float(roll.x), pitch = camera.pitch + Float(roll.y)
        let bend = pilot.stretch
        let cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch)
        for p in engine.particles {
            let x = p.pos.x * cy - p.pos.z * sy, z1 = p.pos.x * sy + p.pos.z * cy
            let y = p.pos.y * cp - z1 * sp, z = p.pos.y * sp + z1 * cp
            let persp = 3 / (3 - z)
            let b = max(0.05, min(1.4, p.brightness)) * (0.35 + 0.65 * (z + 1.3) / 2.6)
            // Jedes Teilchen hängt an einer anderen Stelle des Schweifs, die meisten nah am Kopf; nach hinten wird er schmaler
            let back = pow(Double(p.seed), 1.9), slim = min(1, jelly.length / 40)
            let base = jelly.point(back)
            let shrink = r * (1 - 0.3 * stretch) * (1 - 0.6 * back * slim)
            let o = SIMD2(Double(x * persp), Double(-y * persp)) * shrink
            let bent = SIMD2(o.x * (1 + bend.x) + o.y * bend.y, o.x * bend.y + o.y * (1 - bend.x))
            let at = place(base + bent * jelly.skin(bent))
            out.append(.init(center: at, radius: Float(r) * 0.24 * (0.7 + b * 0.5), kind: 0, color: rgba(c, 0.55 * b), extra: SIMD4(0.45, 0, 0, 0)))
            out.append(.init(center: at, radius: 1.25 * persp * (0.7 + b * 0.4), kind: 1, color: rgba(bright, min(1, 0.25 + b * 0.8)), extra: SIMD4(0.1, 0, 0, 0)))
        }
        for w in pilot.ripples {
            let t = w.age / (SwarmPilot.rippleLife * (w.grand ? 1.6 : 1)), open = 1 - pow(1 - t, 3)
            let fade = Float((1 - t) * (1 - t))
            let at = SIMD2(Float(w.at.x), Float(w.at.y))
            out.append(.init(center: at, radius: Float((12 + (w.grand ? 58 : 34) * open) * scale), kind: 2, color: rgba(c, 0.95 * fade)))
        }
        return out
    }
}
#endif
