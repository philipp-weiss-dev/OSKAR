import React from "react";
import { Composition, continueRender, delayRender, staticFile, Still } from "remotion";
import { Film, Titelbild } from "./Film";
import schnitt from "./schnitt.json";
import { bild, schrift } from "./tokens";

const warten = delayRender("Schrift");
const s = new FontFace(schrift.familie, `url(${staticFile("schrift.ttf")})`, { weight: "400 700" });
s.load().then(() => { document.fonts.add(s); continueRender(warten); });

export const Wurzel: React.FC = () => (
  <>
    <Composition id="Film" component={Film} width={bild.breite} height={bild.hoehe} fps={bild.fps} durationInFrames={Math.round(schnitt.laenge * bild.fps)} />
    <Still id="Thumbnail" component={Titelbild} width={bild.breite} height={bild.hoehe} />
  </>
);
