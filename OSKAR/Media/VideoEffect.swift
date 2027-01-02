#if os(macOS)
import CoreImage
import Foundation
import Metal

/// Übergänge und Bildeffekte als kleine Grafikprogramme (Metal), übersetzt zur Laufzeit. Fehlt ein Effekt, schreibt OSKAR ihn
/// selbst – so wächst das Schnittwerkzeug mit, statt „das kann ich nicht“ zu sagen. Der Code rechnet nur Bildpunkte aus:
/// Auf Dateien, Netz oder Programme kommt er von dort nicht.
/// Geschrieben wird wie bei gl-transitions.com, das kennen die Sprachmodelle gut.
struct VideoEffect: Codable, Sendable {
    enum Kind: String, Codable, Sendable { case transition, look }
    var name: String
    var kind: Kind
    var about: String
    var code: String
    /// Andere Namen, unter denen er gefunden wird.
    var also: [String] = []

    struct Problem: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    // MARK: Bibliothek

    static var folder: URL {
        #if DEBUG
        if let t = ProcessInfo.processInfo.environment["OSKAR_FILES_TEST"] { return URL(fileURLWithPath: t, isDirectory: true).appendingPathComponent("Effekte") }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OSKAR/Effekte")
    }

    static var own: [VideoEffect] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(VideoEffect.self, from: $0) } }
    }

    static func find(_ name: String, _ kind: Kind) -> VideoEffect? {
        let n = key(name)
        return (own + builtIn).first { $0.kind == kind && (key($0.name) == n || $0.also.contains { key($0) == n }) }
    }

    static func catalog(_ kind: Kind) -> String {
        (builtIn + own).filter { $0.kind == kind }.map { "\($0.name) (\($0.about.prefix(60)))" }.joined(separator: ", ")
    }

    static func key(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil).replacingOccurrences(of: "ß", with: "ss").filter { $0.isLetter || $0.isNumber }
    }

    static let reserved: Set<String> = ["none", "crossfade", "black", "bw", "sepia", "warm", "cold", "vintage", "vivid"]

    /// Übersetzen, an Testbildern prüfen und erst dann dauerhaft ablegen.
    static func make(name: String, kind: Kind, about: String, code: String) throws -> String {
        let id = key(name)
        guard !id.isEmpty, id.count <= 40 else { throw Problem("name fehlt oder ist zu lang.") }
        guard !reserved.contains(id), !builtIn.contains(where: { key($0.name) == id || $0.also.contains { key($0) == id } }) else {
            throw Problem("„\(name)“ gibt es schon eingebaut – nimm es direkt oder wähle einen anderen Namen.")
        }
        let effect = VideoEffect(name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, about: about, code: code)
        try EffectRunner(effect).check()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(effect).write(to: folder.appendingPathComponent(id + ".json"), options: .atomic)
        return "„\(effect.name)“ ist gebaut, an Testbildern geprüft und dauerhaft gespeichert. Jetzt video mit "
            + (kind == .transition ? "transition" : "effect") + " \"\(effect.name)\" aufrufen."
    }

    static func delete(_ name: String) throws -> String {
        let file = folder.appendingPathComponent(key(name) + ".json")
        guard !key(name).isEmpty, FileManager.default.fileExists(atPath: file.path) else { throw Problem("Keinen selbst gebauten Effekt „\(name)“ gefunden.") }
        try FileManager.default.removeItem(at: file)
        return "„\(name)“ gelöscht."
    }

    static let description = "Erweitert dein Schnittwerkzeug: baut einen neuen Übergang oder Bildeffekt für video und speichert ihn dauerhaft. Wünscht der Nutzer einen Effekt, den video noch nicht hat "
        + "(Schneefall, Glitzer, Buchseite, Kino-Look …), sag NIE, dass das nicht geht – bau ihn hiermit und schneide dann mit video. Ohne Rückfrage, der Code rechnet nur Bildpunkte. "
        + "Code wie bei gl-transitions.com (GLSL-Schreibweise, vec2/mix/smoothstep/mod gehen). Koordinaten uv von 0 bis 1, Ursprung unten links; ratio = Breite/Höhe; rnd(vec2) liefert Zufall 0–1. "
        + "kind transition: Funktion `vec4 transition(vec2 uv)` mit progress (0→1), getFromColor(uv), getToColor(uv); bei progress 0 genau das alte, bei 1 genau das neue Bild. "
        + "kind look: Funktion `vec4 look(vec2 uv)` mit getColor(uv), time (Sekunden im Film), progress (0→1 im Clip) – auch bewegte Überlagerungen wie Schnee oder Funken. "
        + "Hilfsfunktionen und `const float x = 0.5;` davor sind erlaubt, kein uniform ohne Wert, kein out/inout, kein #include. "
        + "Beispiel: vec4 transition(vec2 uv) { float d = distance(uv*vec2(ratio,1.0), vec2(ratio,1.0)*0.5); float r = progress*length(vec2(ratio,1.0))*0.52; return mix(getToColor(uv), getFromColor(uv), smoothstep(r-0.02*progress, r, d)); } "
        + "Mach es deutlich sichtbar und schön: Formen groß genug, mit hellem Rand, Glanz oder Schein, damit man sie auch bei ähnlichen Fotos erkennt; runde Formen brauchen uv*vec2(ratio,1.0), sonst werden sie eiförmig. "
        + "Ein Übergang deckt das neue Bild bis progress 0.75 zum großen Teil durch die Formen selbst auf – viele, wachsende oder dichte Formen statt am Ende schnell überzublenden; Leuchten bei progress 0 und 1 auf null. "
        + "Vorlage für viele Formen (Blasen, Herzen, Blätter): vec2 q = uv*vec2(ratio,1.0)*7.0; dann in einer 3×3-Schleife über die Nachbarzellen g = floor(q)+vec2(x,y) je eine Form um g+0.5 mit wachsendem Radius bis etwa 1.1 – ohne Nachbarzellen werden Formen am Zellrand abgeschnitten. "
        + "Der vollständige Code eingebauter Effekte ist mit read abrufbar, z. B. stars. "
        + "Meldet das Werkzeug einen Fehler, verbessere den Code und ruf es noch einmal auf."

    // MARK: Eingebaut

    private static func t(_ name: String, _ about: String, _ also: [String], _ code: String) -> VideoEffect { .init(name: name, kind: .transition, about: about, code: code, also: also) }
    private static func l(_ name: String, _ about: String, _ also: [String], _ code: String) -> VideoEffect { .init(name: name, kind: .look, about: about, code: code, also: also) }

    private static let starShape = """
    float starSide(vec2 p, float r) {
      vec2 k1 = vec2(0.809016994, -0.587785252), k2 = vec2(-0.809016994, -0.587785252);
      p.x = abs(p.x); p -= 2.0*max(dot(k1,p),0.0)*k1; p -= 2.0*max(dot(k2,p),0.0)*k2; p.x = abs(p.x); p.y -= r;
      vec2 ba = 0.45*vec2(0.587785252, 0.809016994) - vec2(0.0, 1.0);
      float h = clamp(dot(p,ba)/dot(ba,ba), 0.0, r);
      return length(p-ba*h)*sign(p.y*ba.x-p.x*ba.y);
    }
    vec2 turn(vec2 p, float a) { return vec2(cos(a)*p.x-sin(a)*p.y, sin(a)*p.x+cos(a)*p.y); }
    float mid() { return smoothstep(0.0,0.1,progress)*smoothstep(1.0,0.85,progress); }

    """

    static let builtIn: [VideoEffect] = [
        t("star", "großer Stern öffnet sich, mit Goldrand und Funkeln", ["stern", "sternblende", "starwipe", "sternuebergang", "sternübergang"], starShape + """
        vec4 transition(vec2 uv) {
          vec2 p = (uv-0.5)*vec2(ratio,1.0);
          float r = pow(progress,1.7)*length(vec2(ratio,1.0))*0.5/0.36;
          float d = starSide(turn(p,(1.0-progress)*1.3), r);
          vec4 c = mix(getToColor(uv), getFromColor(uv), smoothstep(-0.002,0.002,d));
          c = progress <= 0.0 ? getFromColor(uv) : c;
          float glow = (exp(-abs(d)*90.0) + 0.45*exp(-abs(d)*16.0))*mid();
          vec2 g = floor(p*16.0), q = fract(p*16.0)-0.5;
          float tw = rnd(g), near = exp(-abs(d)*9.0);
          vec2 o = q-(vec2(rnd(g+3.1),rnd(g+7.7))-0.5)*0.6;
          float spark = starSide(turn(o,tw*6.0+progress*3.0), 0.05+0.14*abs(sin(progress*9.0+tw*6.28))) < 0.0 ? 1.0 : 0.0;
          glow += spark*near*step(0.45,tw)*mid()*0.9;
          return vec4(c.rgb + vec3(1.0,0.84,0.45)*glow, 1.0);
        }
        """),
        t("stars", "viele kleine Sterne decken das neue Bild auf", ["sterne", "sternenregen", "sternchen", "sternenuebergang", "sternenübergang", "sparkle", "glitzer"], starShape + """
        vec4 transition(vec2 uv) {
          float n = 7.0; vec2 p = uv*vec2(ratio,1.0)*n;
          float show = 0.0, rim = 0.0;
          for (int y=-1; y<=1; y++) for (int x=-1; x<=1; x++) {
            vec2 g = floor(p)+vec2(float(x),float(y));
            float h = rnd(g);
            float when = 0.55*(0.6*h + 0.4*g.x/(n*ratio));
            float k = clamp((progress-when)/0.45, 0.0, 1.0);
            if (k <= 0.0) continue;
            float d = starSide(turn(p-g-0.5, (1.0-k)*2.5+h*6.0), k*k*2.3);
            show = max(show, 1.0-smoothstep(-0.02,0.02,d));
            rim = max(rim, exp(-abs(d)*14.0)*(1.0-k));
          }
          vec4 c = mix(getFromColor(uv), getToColor(uv), max(show, smoothstep(0.93,1.0,progress)));
          return vec4(c.rgb + vec3(1.0,0.88,0.55)*rim*mid(), 1.0);
        }
        """),
        t("circle", "Kreis öffnet sich", ["kreis", "iris", "kreisblende"], """
        vec4 transition(vec2 uv) {
          float d = length((uv-0.5)*vec2(ratio,1.0)), r = progress*(length(vec2(ratio,1.0))*0.5+0.02);
          return mix(getToColor(uv), getFromColor(uv), smoothstep(r-0.015,r,d));
        }
        """),
        t("bubbles", "Seifenblasen steigen auf und geben das neue Bild frei", ["seifenblasen", "blasen", "luftblasen"], """
        vec4 transition(vec2 uv) {
          float n = 5.0, show = 0.0; vec3 shine = vec3(0.0); vec2 q = uv*vec2(ratio,1.0)*n; q.y -= progress*2.2;
          float on = smoothstep(0.0,0.08,progress)*smoothstep(1.0,0.88,progress);
          for (int y=-1; y<=1; y++) for (int x=-1; x<=1; x++) {
            vec2 g = floor(q)+vec2(float(x),float(y)); float h = rnd(g+5.0);
            float k = clamp((progress-0.45*(0.35*h+0.65*clamp((g.y+progress*2.2)/n,0.0,1.0)))/0.5, 0.0, 1.0); if (k <= 0.0) continue;
            float r = k*(0.25+1.0*k); vec2 o = q-g-0.5-(vec2(h,rnd(g+9.0))-0.5)*0.5*(1.0-k); float d = length(o);
            show = max(show, 1.0-smoothstep(r-0.03,r,d));
            float rim = exp(-abs(d-r)*22.0)*(1.0-k*k), a = atan(o.y,o.x);
            shine += rim*(0.55+0.45*cos(vec3(0.0,2.1,4.2)+a*2.0+h*6.0)) + vec3(1.0)*smoothstep(0.16*r+0.01,0.0,length(o-vec2(-0.38,0.42)*r))*0.8*(1.0-k*k);
          }
          vec4 c = mix(getFromColor(uv), getToColor(uv), max(show, smoothstep(0.9,1.0,progress)));
          return vec4(c.rgb + shine*on, 1.0);
        }
        """),
        t("heart", "Herz öffnet sich", ["herz", "herzblende"], """
        vec4 transition(vec2 uv) {
          if (progress <= 0.0) return getFromColor(uv);
          float s = pow(progress,1.6)*length(vec2(ratio,1.0))*1.9;
          vec2 p = (uv-vec2(0.5,0.47))*vec2(ratio,1.0)/s*2.4;
          float a = p.x*p.x+p.y*p.y-0.3;
          float f = a*a*a - p.x*p.x*p.y*p.y*p.y;
          return mix(getToColor(uv), getFromColor(uv), max(0.0, smoothstep(-0.0005,0.0005,f)-smoothstep(0.92,1.0,progress)));
        }
        """),
        t("wipe", "weiche Kante wischt von links nach rechts", ["wisch", "wischen", "wischblende"], """
        vec4 transition(vec2 uv) { float e = progress*1.12-0.06; return mix(getToColor(uv), getFromColor(uv), smoothstep(e-0.06,e+0.06,uv.x)); }
        """),
        t("push", "neues Bild schiebt das alte nach links hinaus", ["slide", "schieben", "schub"], """
        vec4 transition(vec2 uv) { float e = progress*progress*(3.0-2.0*progress); vec2 p = uv+vec2(e,0.0); return p.x < 1.0 ? getFromColor(p) : getToColor(p-vec2(1.0,0.0)); }
        """),
        t("zoom", "schneller Zoom mit Bewegungsunschärfe", ["zoomblur", "hineinzoomen"], """
        vec4 transition(vec2 uv) {
          float w = sin(progress*3.14159265)*0.45, m = smoothstep(0.3,0.7,progress);
          vec4 c = vec4(0.0);
          for (int i=0; i<20; i++) { float k = 1.0-w*(0.3+0.7*(float(i)+rnd(uv))/20.0); vec2 p = 0.5+(uv-0.5)*k; c += mix(getFromColor(p),getToColor(p),m); }
          return c/20.0;
        }
        """),
        t("spin", "Bild dreht sich ins nächste", ["drehen", "wirbel", "swirl"], """
        vec4 transition(vec2 uv) {
          vec2 p = (uv-0.5)*vec2(ratio,1.0); float l = length(p), a = sin(progress*3.14159265)*5.0*max(0.0,0.9-l);
          p = vec2(cos(a)*p.x-sin(a)*p.y, sin(a)*p.x+cos(a)*p.y)/vec2(ratio,1.0)+0.5;
          return mix(getFromColor(p), getToColor(p), smoothstep(0.3,0.7,progress));
        }
        """),
        t("glitch", "digitale Bildstörung", ["stoerung", "störung", "bildstoerung"], """
        vec4 transition(vec2 uv) {
          float w = sin(progress*3.14159265), s = floor(progress*14.0);
          float row = floor(uv.y*(8.0+rnd(vec2(s,1.0))*26.0)), o = (rnd(vec2(row,s))-0.5)*0.35*w*step(0.45,rnd(vec2(s,row)));
          float m = step(rnd(vec2(row,s+9.0))*0.8+0.1, progress), c = 0.012*w;
          vec2 p = vec2(fract(uv.x+o),uv.y);
          vec4 a = mix(getFromColor(p),getToColor(p),m), r = mix(getFromColor(p+vec2(c,0.0)),getToColor(p+vec2(c,0.0)),m), b = mix(getFromColor(p-vec2(c,0.0)),getToColor(p-vec2(c,0.0)),m);
          return vec4(r.r,a.g,b.b,1.0);
        }
        """),
        t("pixel", "zerfällt in Klötzchen und setzt sich neu zusammen", ["pixelate", "verpixeln", "kloetzchen"], """
        vec4 transition(vec2 uv) {
          float w = min(progress,1.0-progress)*2.0; if (w < 0.02) return progress < 0.5 ? getFromColor(uv) : getToColor(uv);
          vec2 s = vec2(1.0,ratio)*0.07*w; vec2 p = (floor((uv-0.5)/s)+0.5)*s+0.5;
          return mix(getFromColor(p),getToColor(p),smoothstep(0.4,0.6,progress));
        }
        """),
        t("clock", "Uhrzeiger wischt im Kreis", ["uhr", "uhrblende"], """
        vec4 transition(vec2 uv) {
          if (progress <= 0.0) return getFromColor(uv);
          vec2 p = (uv-0.5)*vec2(ratio,1.0); float a = atan(p.x,p.y)/6.2831853; a = a < 0.0 ? a+1.0 : a;
          return a < progress ? getToColor(uv) : getFromColor(uv);
        }
        """),
        t("blinds", "Jalousie", ["jalousie", "lamellen", "streifen"], """
        vec4 transition(vec2 uv) { return fract(uv.y*9.0) < progress ? getToColor(uv) : getFromColor(uv); }
        """),
        t("burn", "Bild verbrennt mit Glutrand", ["verbrennen", "feuer"], """
        float nz(vec2 p) { vec2 i = floor(p), f = fract(p); f = f*f*(3.0-2.0*f); return mix(mix(rnd(i),rnd(i+vec2(1.0,0.0)),f.x),mix(rnd(i+vec2(0.0,1.0)),rnd(i+vec2(1.0,1.0)),f.x),f.y); }
        vec4 transition(vec2 uv) {
          vec2 p = uv*vec2(ratio,1.0); float n = nz(p*4.0)*0.55+nz(p*11.0)*0.3+nz(p*32.0)*0.15;
          float d = n-(progress*1.3-0.15), w = smoothstep(0.0,0.1,progress)*smoothstep(1.0,0.9,progress);
          vec4 c = d < 0.0 ? getToColor(uv) : getFromColor(uv);
          c.rgb *= d > 0.0 ? mix(1.0, smoothstep(0.0,0.12,d), w) : 1.0;
          return vec4(c.rgb + vec3(1.0,0.42,0.08)*exp(-abs(d)*55.0)*1.3*w, 1.0);
        }
        """),
        t("flash", "weißer Blitz", ["blitz", "weissblende", "weißblende", "white"], """
        vec4 transition(vec2 uv) { vec4 c = progress < 0.5 ? getFromColor(uv) : getToColor(uv); return vec4(mix(c.rgb, vec3(1.0), pow(sin(progress*3.14159265),2.0)), 1.0); }
        """),
        l("snow", "Schneefall", ["schnee", "schneefall"], """
        vec4 look(vec2 uv) {
          vec3 c = getColor(uv).rgb; float s = 0.0;
          for (int i=0; i<5; i++) {
            float k = 7.0+float(i)*5.0; vec2 p = uv*vec2(ratio,1.0)*k; p.y += time*(3.2-0.25*float(i)); p.x += sin(time*0.7+float(i)*2.0+p.y*0.25)*0.5+float(i)*3.7;
            vec2 g = floor(p), q = fract(p)-0.5; float h = rnd(g+float(i)*17.0);
            s += smoothstep(0.13,0.03,length(q-(vec2(h,fract(h*57.0))-0.5)*0.6))*step(0.55,h)*(0.95-0.13*float(i));
          }
          return vec4(mix(c, vec3(1.0), min(s,0.95)), 1.0);
        }
        """),
        l("sparkles", "funkelnde Sterne über dem Bild", ["funkeln", "glitzern", "sternenfunkeln"], """
        vec4 look(vec2 uv) {
          vec3 c = getColor(uv).rgb; float s = 0.0;
          for (int i=0; i<3; i++) {
            vec2 p = uv*vec2(ratio,1.0)*(5.0+float(i)*4.0)+float(i)*5.3; vec2 g = floor(p), q = fract(p)-0.5; float h = rnd(g+float(i)*9.0);
            q -= (vec2(h,fract(h*91.0))-0.5)*0.5; float w = pow(max(0.0,sin(time*2.2+h*40.0)),6.0)*step(0.5,h);
            s += w*(0.006/(abs(q.x)+0.012)*smoothstep(0.35,0.0,abs(q.y))*0.006/(abs(q.y)+0.012)*6.0 + smoothstep(0.06,0.0,length(q)));
          }
          return vec4(c+vec3(1.0,0.93,0.72)*min(s,1.2), 1.0);
        }
        """),
        l("film", "alter Film mit Korn, Kratzern und Flackern", ["filmkorn", "korn", "oldfilm", "stummfilm"], """
        vec4 look(vec2 uv) {
          float f = floor(time*16.0); vec3 c = getColor(uv+vec2(0.0,(rnd(vec2(f,2.0))-0.5)*0.003)).rgb;
          float g = dot(c,vec3(0.3,0.59,0.11)); c = mix(vec3(g)*vec3(1.05,0.95,0.78),c,0.25);
          c += (rnd(uv*900.0+f)-0.5)*0.11; c *= 0.94+0.08*rnd(vec2(f,5.0));
          c += 0.3*smoothstep(0.0012,0.0,abs(uv.x-rnd(vec2(f,8.0))))*step(0.6,rnd(vec2(f,9.0)));
          return vec4(c*(1.0-0.55*pow(length(uv-0.5)*1.3,2.5)),1.0);
        }
        """),
        l("vignette", "dunkle Ränder, Kino-Look", ["kino", "cinematic"], """
        vec4 look(vec2 uv) { vec3 c = getColor(uv).rgb; c = mix(c, c*c*(3.0-2.0*c), 0.35); c *= mix(vec3(0.93,1.0,1.06),vec3(1.06,1.0,0.93),dot(c,vec3(0.333))); return vec4(c*(1.0-0.5*smoothstep(0.35,0.85,length(uv-0.5))),1.0); }
        """),
    ]
}

/// Ein übersetzter Effekt, bereit zum Rechnen. Wird immer nur von einem Film gleichzeitig benutzt.
final class EffectRunner: @unchecked Sendable {
    let effect: VideoEffect
    private let device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLComputePipelineState
    private var inputs: [MTLTexture] = [], outputs: [MTLTexture] = [], turn = 0
    private static let space = CGColorSpace(name: CGColorSpace.itur_709)!

    init(_ effect: VideoEffect) throws {
        self.effect = effect
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { throw VideoEffect.Problem("Keine Grafikeinheit verfügbar.") }
        device = d; queue = q
        let code = effect.code
        guard code.utf8.count <= 20_000 else { throw VideoEffect.Problem("Der Code ist zu lang (höchstens 20.000 Zeichen).") }
        // Fremde Dateien einbinden könnte deren Inhalt in Fehlermeldungen zeigen
        guard code.range(of: #"#\s*(include|import|pragma|line|embed)|__asm|\basm\b|\\\s*\n|\?\?[=/(]|%:"#, options: .regularExpression) == nil else {
            throw VideoEffect.Problem("#include, #import, #pragma und asm sind nicht erlaubt.")
        }
        let entry = effect.kind == .transition ? "transition" : "look"
        guard code.range(of: entry + #"\s*\("#, options: .regularExpression) != nil else { throw VideoEffect.Problem("Es fehlt die Funktion vec4 \(entry)(vec2 uv).") }
        let options = MTLCompileOptions()
        if #available(macOS 15.0, *) { options.mathMode = .safe }
        do {
            let library = try d.makeLibrary(source: Self.before + "\n#line 1 \"effekt\"\n" + code + "\n" + Self.after(entry), options: options)
            guard let f = library.makeFunction(name: "oskarEffect") else { throw VideoEffect.Problem("Der Effekt ließ sich nicht laden.") }
            pipeline = try d.makeComputePipelineState(function: f)
        } catch let e as VideoEffect.Problem { throw e } catch {
            let lines = error.localizedDescription.split(separator: "\n").filter { $0.contains("error:") || $0.hasPrefix(" ") }.prefix(14)
            throw VideoEffect.Problem("Der Code lässt sich nicht übersetzen:\n" + (lines.isEmpty ? String(error.localizedDescription.prefix(900)) : lines.joined(separator: "\n")))
        }
    }

    private static let before = """
    #include <metal_stdlib>
    using namespace metal;
    #define vec2 float2
    #define vec3 float3
    #define vec4 float4
    #define ivec2 int2
    #define ivec3 int3
    #define mat2 float2x2
    #define mat3 float3x3
    #define inversesqrt rsqrt
    #define uniform
    #define highp
    #define mediump
    #define lowp
    static inline float atan(float y, float x) { return atan2(y, x); }
    static inline float mod(float a, float b) { return a - b*floor(a/b); }
    static inline float2 mod(float2 a, float b) { return a - b*floor(a/b); }
    static inline float2 mod(float2 a, float2 b) { return a - b*floor(a/b); }
    static inline float3 mod(float3 a, float b) { return a - b*floor(a/b); }
    static inline float rnd(float2 p) { float3 q = fract(float3(p.x, p.y, p.x)*0.1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y)*q.z); }
    struct Effect {
      texture2d<float> texA, texB;
      float progress, time, ratio;
      float4 getFromColor(float2 uv) { constexpr sampler s(filter::linear, address::clamp_to_edge); return texA.sample(s, uv, level(0)); }
      float4 getColor(float2 uv) { return getFromColor(uv); }
      float4 getToColor(float2 uv) { constexpr sampler s(filter::linear, address::clamp_to_edge); return texB.sample(s, uv, level(0)); }
    """
    private static func after(_ entry: String) -> String { """
    };
    kernel void oskarEffect(texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]], texture2d<float, access::write> o [[texture(2)]],
                            constant float4& u [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
      if (at.x >= o.get_width() || at.y >= o.get_height()) return;
      Effect e; e.texA = a; e.texB = b; e.progress = u.x; e.time = u.y; e.ratio = u.z;
      float4 c = e.\(entry)((float2(at) + 0.5)/float2(o.get_width(), o.get_height()));
      o.write(float4(select(saturate(c.rgb), float3(0.0), isnan(c.rgb)), 1.0), at);
    }
    """ }

    func apply(_ a: CIImage, _ b: CIImage? = nil, size: CGSize, progress: Double, time: Double, context: CIContext) throws -> CIImage {
        let w = Int(size.width), h = Int(size.height)
        if outputs.first?.width != w || outputs.first?.height != h {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite, .renderTarget]; d.storageMode = .private
            // Je Bild höchstens drei Ergebnisse gleichzeitig in Gebrauch (zwei Clips, ein Übergang)
            inputs = (0..<2).compactMap { _ in device.makeTexture(descriptor: d) }
            outputs = (0..<4).compactMap { _ in device.makeTexture(descriptor: d) }
            guard inputs.count == 2, outputs.count == 4 else { throw VideoEffect.Problem("Zu wenig Grafikspeicher für den Effekt.") }
        }
        guard let buffer = queue.makeCommandBuffer() else { throw VideoEffect.Problem("Die Grafikeinheit antwortet nicht.") }
        let frame = CGRect(origin: .zero, size: size)
        context.render(a, to: inputs[0], commandBuffer: buffer, bounds: frame, colorSpace: Self.space)
        if let b { context.render(b, to: inputs[1], commandBuffer: buffer, bounds: frame, colorSpace: Self.space) }
        let out = outputs[turn]; turn = (turn + 1) % outputs.count
        guard let pass = buffer.makeComputeCommandEncoder() else { throw VideoEffect.Problem("Die Grafikeinheit antwortet nicht.") }
        var u = SIMD4<Float>(Float(progress), Float(time), Float(size.width / size.height), 0)
        pass.setComputePipelineState(pipeline)
        pass.setTexture(inputs[0], index: 0); pass.setTexture(inputs[b == nil ? 0 : 1], index: 1); pass.setTexture(out, index: 2)
        pass.setBytes(&u, length: 16, index: 0)
        let tw = pipeline.threadExecutionWidth, th = max(1, pipeline.maxTotalThreadsPerThreadgroup / tw)
        pass.dispatchThreadgroups(MTLSize(width: (w + tw - 1) / tw, height: (h + th - 1) / th, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
        pass.endEncoding()
        buffer.commit(); buffer.waitUntilCompleted()
        if let e = buffer.error { throw VideoEffect.Problem("Der Effekt „\(effect.name)“ rechnet zu lange oder bricht ab (Endlosschleife?): \(e.localizedDescription)") }
        guard let image = CIImage(mtlTexture: out, options: [.colorSpace: Self.space]) else { throw VideoEffect.Problem("Der Effekt lieferte kein Bild.") }
        return image
    }

    // MARK: Prüfen

    /// Probelauf an zwei Testbildern: Beginnt und endet der Übergang sauber, passiert dazwischen etwas, ist nichts schwarz?
    func check() throws {
        let context = CIContext(options: [.cacheIntermediates: false])
        for size in [CGSize(width: 192, height: 108), CGSize(width: 108, height: 192)] {
            let frame = CGRect(origin: .zero, size: size)
            func gradient(_ a: CIColor, _ b: CIColor, flipped: Bool) -> CIImage {
                let f = CIFilter(name: "CILinearGradient")!
                f.setValue(CIVector(x: flipped ? size.width : 0, y: 0), forKey: "inputPoint0"); f.setValue(CIVector(x: flipped ? 0 : size.width, y: size.height), forKey: "inputPoint1")
                f.setValue(a, forKey: "inputColor0"); f.setValue(b, forKey: "inputColor1")
                // Muster darüber, sonst wären Verzerrungen (Zoom, Drehen, Verpixeln) auf dem glatten Verlauf nicht messbar
                let p = CIFilter(name: "CICheckerboardGenerator")!
                p.setValue(CIVector(x: flipped ? 5 : 0, y: 0), forKey: "inputCenter"); p.setValue(flipped ? 13 : 17, forKey: "inputWidth"); p.setValue(1, forKey: "inputSharpness")
                p.setValue(CIColor(red: 0, green: 0, blue: 0, alpha: 0.35), forKey: "inputColor0"); p.setValue(CIColor(red: 1, green: 1, blue: 1, alpha: 0), forKey: "inputColor1")
                return p.outputImage!.composited(over: f.outputImage!).cropped(to: frame)
            }
            let one = gradient(CIColor(red: 0.85, green: 0.3, blue: 0.2), CIColor(red: 0.5, green: 0.6, blue: 0.15), flipped: false)
            let two = gradient(CIColor(red: 0.15, green: 0.35, blue: 0.85), CIColor(red: 0.3, green: 0.75, blue: 0.7), flipped: true)
            let a = pixels(one, frame, context), b = pixels(two, frame, context)
            func difference(_ x: [UInt8], _ y: [UInt8]) -> Double { zip(x, y).reduce(0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(x.count) / 255 }
            /// Wie ungleichmäßig alt und neu verteilt sind, plus eigene Farben des Effekts. Bloßes Überblenden ergibt fast 0.
            func structure(_ s: [UInt8], _ x: [UInt8], _ y: [UInt8]) -> Double {
                var sum = 0.0, squares = 0.0, rest = 0.0, n = 0.0
                for i in stride(from: 0, to: s.count - 2, by: 3) {
                    var dot = 0.0, len = 0.0
                    for c in i..<i + 3 { let d = Double(y[c]) - Double(x[c]); dot += (Double(s[c]) - Double(x[c])) * d; len += d * d }
                    guard len > 400 else { continue }
                    let m = min(max(dot / len, -0.5), 1.5); var off = 0.0
                    for c in i..<i + 3 { let e = Double(x[c]) + m * (Double(y[c]) - Double(x[c])) - Double(s[c]); off += e * e }
                    sum += m; squares += m * m; rest += (off / 3).squareRoot() / 255; n += 1
                }
                guard n > 0 else { return 1 }
                return max(0, squares / n - (sum / n) * (sum / n)).squareRoot() + rest / n
            }
            func bright(_ x: [UInt8]) -> Double { x.reduce(0) { $0 + Double($1) } / Double(x.count) / 255 }
            if effect.kind == .transition {
                func at(_ p: Double) throws -> [UInt8] { pixels(try apply(one, two, size: size, progress: p, time: p, context: context), frame, context) }
                let start = try at(0), end = try at(1)
                guard difference(start, a) < 0.03 else { throw VideoEffect.Problem("Bei progress 0 muss genau das alte Bild zu sehen sein (getFromColor(uv)), sonst springt der Film. Abweichung \(Int(difference(start, a) * 100)) %.") }
                guard difference(end, b) < 0.03 else { throw VideoEffect.Problem("Bei progress 1 muss genau das neue Bild zu sehen sein (getToColor(uv)), sonst springt der Film. Abweichung \(Int(difference(end, b) * 100)) %.") }
                let steps = try [0.25, 0.5, 0.75].map(at)
                let share = difference(steps[2], a) / max(difference(a, b), 0.001)
                guard share > 0.3 || structure(steps[1], a, b) > 0.35 else { throw VideoEffect.Problem("Man sieht zu wenig: Bei progress 0.75 ist erst \(Int(share * 100)) % des Bildes verändert. Mach die Formen größer, zahlreicher oder lass sie wachsen, und gib ihnen einen hellen Rand.") }
                guard (steps.map { structure($0, a, b) }.max() ?? 0) > 0.035 else {
                    throw VideoEffect.Problem("Das sieht aus wie eine gewöhnliche Überblendung, die Formen selbst sind nicht zu sehen. Zeichne sie deutlich (groß, zahlreich, farbig oder mit hellem Rand) und decke das neue Bild nur dort auf, wo sie sind, statt mix über das ganze Bild zu legen.")
                }
                guard steps.contains(where: { difference($0, a) > 0.01 && difference($0, b) > 0.01 }) else { throw VideoEffect.Problem("Dazwischen ist nichts zu sehen: Der Übergang springt direkt vom alten zum neuen Bild. Nutze progress.") }
            } else {
                let shots = try [0.5, 1.7, 3.1].map { pixels(try apply(one, size: size, progress: $0 / 4, time: $0, context: context), frame, context) }
                guard shots.contains(where: { difference($0, a) > 0.002 }) else { throw VideoEffect.Problem("Der Effekt verändert das Bild nicht.") }
                guard shots.contains(where: { bright($0) > 0.03 }) else { throw VideoEffect.Problem("Der Effekt macht das Bild schwarz. Nutze getColor(uv).") }
            }
        }
    }

    private func pixels(_ i: CIImage, _ frame: CGRect, _ context: CIContext) -> [UInt8] {
        let w = Int(frame.width), h = Int(frame.height)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        context.render(i, toBitmap: &data, rowBytes: w * 4, bounds: frame, format: .RGBA8, colorSpace: Self.space)
        // Deckkraft ist überall gleich und verwässert nur den Vergleich
        return data.enumerated().filter { $0.offset % 4 != 3 }.map(\.element)
    }
}
#endif
