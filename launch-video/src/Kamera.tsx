import React from "react";
import { AbsoluteFill, interpolate, useCurrentFrame, useVideoConfig } from "remotion";
import { bild, farbe, radius, schatten, weich } from "./tokens";

/** Blickpunkt in Anteilen des Fensters (0…1) und Breite des Fensters im Bild in Pixeln. */
export type Blick = { x: number; y: number; breite: number };

/** Fährt von einem Blick zum nächsten. Das Fenster bleibt flach, bewegt wird nur der Ausschnitt. */
export const Kamera: React.FC<{
  seiten: number; // Breite / Höhe der Aufnahme
  von: Blick;
  nach?: Blick;
  start?: number; // Sekunden
  dauer?: number;
  versatz?: number; // Bildmitte nach unten verschieben (Platz für Text)
  rahmen?: boolean; // ohne Rahmen geht das schwarze Fenster nahtlos in Schwarz über
  children: React.ReactNode;
}> = ({ rahmen = true, seiten, von, nach = von, start = 0, dauer = 1, versatz = 0, children }) => {
  const s = useCurrentFrame() / useVideoConfig().fps;
  const k = interpolate(s, [start, start + dauer], [0, 1], { easing: weich, extrapolateLeft: "clamp", extrapolateRight: "clamp" });
  const m = (a: number, b: number) => a + (b - a) * k;
  // Breite geometrisch überblenden: gleichmäßig empfundene Fahrt
  const breite = von.breite * Math.pow(nach.breite / von.breite, k);
  const hoehe = breite / seiten;
  const basis = bild.breite;
  return (
    <AbsoluteFill style={{ backgroundColor: rahmen ? farbe.flaeche : farbe.schwarz, overflow: "hidden" }}>
      <div
        style={{
          position: "absolute", left: 0, top: 0, width: basis, height: basis / seiten, transformOrigin: "0 0",
          transform: `translate(${bild.breite / 2 - m(von.x, nach.x) * breite}px, ${bild.hoehe / 2 + versatz - m(von.y, nach.y) * hoehe}px) scale(${breite / basis})`,
          borderRadius: radius, overflow: "hidden", boxShadow: schatten, backgroundColor: farbe.schwarz,
        }}
      >
        {children}
        {rahmen && <div style={{ position: "absolute", inset: 0, borderRadius: radius, boxShadow: `inset 0 0 0 ${basis / breite}px ${farbe.kante}` }} />}
      </div>
    </AbsoluteFill>
  );
};
