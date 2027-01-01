import React from "react";
import { AbsoluteFill, Audio, Img, interpolate, OffthreadVideo, Sequence, staticFile, useCurrentFrame, useVideoConfig } from "remotion";
import { Balken } from "./Balken";
import { Blick, Kamera } from "./Kamera";
import { Satz } from "./Text";
import texte from "./texte.json";
import { bild, blende, farbe, rand, raster, schrift, weich } from "./tokens";

/** Schnitte liegen auf den Taktschlägen des Songs (Sekunden im Film). */
export const T = {
  song2: 7.0, balkenVon: 8.4, balkenBis: 10.8,
  wecker: 15.24, safewake: 22.23, tafel: 25.72, tafelNah: 29.22,
  packliste: 32.71, wunsch: 35.38, bauen: 37.55, fertig: 42.97, tanz: 46.47, schluss: 51.71, logo: 55.2, ende: 60,
} as const;
const SEITEN = 16 / 9;

/** Blickpunkte im App-Fenster (Anteile) und Fensterbreite im Bild. 3840 = volle Auflösung der Aufnahme. */
const B = {
  eingabe: { x: 0.5, y: 0.945, breite: 3840 },
  chat: { x: 0.5, y: 0.64, breite: 3400 },
  totale: { x: 0.5, y: 0.5, breite: 1920 },
  weckerVon: { x: 0.5, y: 0.8, breite: 3000 },
  weckerNach: { x: 0.437, y: 0.64, breite: 3600 },
  safewake: { x: 0.421, y: 0.585, breite: 3840 },
  tafel: { x: 0.5, y: 0.5, breite: 2240 },
  formelVon: { x: 0.5, y: 0.5, breite: 3200 },
  formelNach: { x: 0.5, y: 0.52, breite: 3600 },
  listeVon: { x: 0.5, y: 0.62, breite: 3000 },
  listeNach: { x: 0.5, y: 0.635, breite: 3400 },
  wunsch: { x: 0.5, y: 0.83, breite: 3200 },
  bauenVon: { x: 0.5, y: 0.5, breite: 1920 },
  bauenNach: { x: 0.5, y: 0.525, breite: 1960 },
  tanzVon: { x: 0.5, y: 0.5, breite: 1720 },
  tanzNach: { x: 0.5, y: 0.5, breite: 1880 },
  titel: { x: 0.3, y: 0.47, breite: 2240 },
  fertig: { x: 0.42, y: 0.405, breite: 2500 },
} satisfies Record<string, Blick>;

const Clip: React.FC<{ name: string }> = ({ name }) => <OffthreadVideo muted src={staticFile(`szenen/${name}.mp4`)} style={{ width: "100%", height: "100%", display: "block" }} />;

/** Ein Stück Film von–bis, innen läuft die Zeit ab 0. */
const Szene: React.FC<{ von: number; bis: number; children: React.ReactNode }> = ({ von, bis, children }) => {
  const { fps } = useVideoConfig(); const a = Math.round(von * fps);
  return <Sequence from={a} durationInFrames={Math.round(bis * fps) - a}>{children}</Sequence>;
};

const Ein: React.FC<{ dauer: number; children: React.ReactNode }> = ({ dauer, children }) => {
  const s = useCurrentFrame() / useVideoConfig().fps;
  return <AbsoluteFill style={{ opacity: interpolate(s, [0, dauer], [0, 1], { easing: weich, extrapolateRight: "clamp" }) }}>{children}</AbsoluteFill>;
};

const Logo: React.FC = () => (
  <AbsoluteFill style={{ justifyContent: "center", alignItems: "center" }}>
    <Ein dauer={blende * 2}>
      <AbsoluteFill style={{ justifyContent: "center", alignItems: "center", flexDirection: "column" }}>
        <Img src={staticFile("logo.png")} style={{ width: raster * 30, height: raster * 30 }} />
        <div style={{ marginTop: raster * 4, fontFamily: schrift.familie, fontWeight: schrift.schnittStark, fontSize: schrift.gross, letterSpacing: schrift.enger, lineHeight: 1, color: farbe.text }}>{texte.name}</div>
        <div style={{ marginTop: raster * 4, fontFamily: schrift.familie, fontWeight: schrift.schnittLeicht, fontSize: schrift.klein, color: farbe.leise }}>{texte.adresse}</div>
      </AbsoluteFill>
    </Ein>
  </AbsoluteFill>
);

const Ausblenden: React.FC = () => {
  const s = useCurrentFrame() / useVideoConfig().fps;
  return <AbsoluteFill style={{ backgroundColor: farbe.schwarz, opacity: interpolate(s, [T.ende - 1.5, T.ende - 0.1], [0, 1], { easing: weich, extrapolateLeft: "clamp", extrapolateRight: "clamp" }) }} />;
};

export const Film: React.FC = () => (
  <AbsoluteFill style={{ backgroundColor: farbe.flaeche }}>
    <Audio src={staticFile("ton.wav")} />
    <Szene von={0} bis={T.song2}><Kamera seiten={SEITEN} von={B.eingabe}><Clip name="song1" /></Kamera></Szene>
    <Szene von={T.song2} bis={T.wecker}>
      <Kamera seiten={SEITEN} von={B.chat} nach={B.totale} start={T.balkenVon - T.song2} dauer={4.6}><Clip name="song2" /></Kamera>
    </Szene>
    <Szene von={T.wecker} bis={T.safewake}>
      <Kamera seiten={SEITEN} von={B.weckerVon} nach={B.weckerNach} start={1.2} dauer={4}><Clip name="wecker" /></Kamera>
      <Satz von={4.2} bis={6.99}>{texte.wecker}</Satz>
    </Szene>
    <Szene von={T.safewake} bis={T.tafel}>
      <Kamera seiten={SEITEN} von={B.safewake}><Clip name="safewake" /></Kamera>
      <Satz von={0.4} bis={3.3}>{texte.safewake}</Satz>
    </Szene>
    <Szene von={T.tafel} bis={T.tafelNah}><Kamera seiten={SEITEN} von={B.tafel}><Clip name="tafel1" /></Kamera></Szene>
    <Szene von={T.tafelNah} bis={T.packliste}><Kamera seiten={SEITEN} von={B.formelVon} nach={B.formelNach} dauer={3.5}><Clip name="tafel2" /></Kamera></Szene>
    <Szene von={T.packliste} bis={T.wunsch}><Kamera seiten={SEITEN} von={B.listeVon} nach={B.listeNach} dauer={2.67}><Clip name="packliste" /></Kamera></Szene>
    <Szene von={T.wunsch} bis={T.bauen}><Kamera seiten={SEITEN} von={B.wunsch}><Clip name="werk1" /></Kamera></Szene>
    <Szene von={T.bauen} bis={T.fertig}><Kamera seiten={SEITEN} von={B.bauenVon} nach={B.bauenNach} dauer={5.42}><Clip name="werk2" /></Kamera></Szene>
    <Szene von={T.fertig} bis={T.tanz}>
      <Kamera seiten={SEITEN} von={B.fertig}><Clip name="klimax" /></Kamera>
      <Satz von={0.3} bis={3.49}>{texte.fertig}</Satz>
    </Szene>
    <Szene von={T.tanz} bis={T.schluss}>
      <AbsoluteFill style={{ backgroundColor: farbe.schwarz }}><Kamera rahmen={false} seiten={SEITEN} von={B.tanzVon} nach={B.tanzNach} dauer={5.24}><Clip name="tanz" /></Kamera></AbsoluteFill>
    </Szene>
    <Szene von={T.schluss} bis={T.logo}><Satz von={0.2} bis={3.4} ort="mitte" groesse={schrift.gross}>{texte.schluss}</Satz></Szene>
    <Szene von={T.logo} bis={T.ende}><Logo /></Szene>
    <Balken von={T.balkenVon} bis={T.balkenBis} />
    <Ausblenden />
  </AbsoluteFill>
);

/** Vorschaubild: der tanzende Schwarm und der Auftrag, mit dem alles beginnt. */
export const Titelbild: React.FC = () => (
  <AbsoluteFill style={{ backgroundColor: farbe.schwarz }}>
    <Kamera rahmen={false} seiten={SEITEN} von={B.titel}>
      <OffthreadVideo muted startFrom={Math.round(6.5 * bild.fps)} src={staticFile("szenen/song2.mp4")} style={{ width: "100%", height: "100%", display: "block" }} />
    </Kamera>
    <AbsoluteFill style={{ justifyContent: "center", paddingLeft: rand }}>
      <div style={{ fontFamily: schrift.familie, fontWeight: schrift.schnittStark, fontSize: schrift.gross, letterSpacing: schrift.enger, lineHeight: 1.15, color: farbe.text, whiteSpace: "pre-line" }}>{texte.titelbild}</div>
    </AbsoluteFill>
    <Balken von={-1} bis={0} />
  </AbsoluteFill>
);
