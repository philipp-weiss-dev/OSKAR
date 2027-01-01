import React from "react";
import { AbsoluteFill, interpolate, useCurrentFrame, useVideoConfig } from "remotion";
import { bild, farbe, weich } from "./tokens";

/** 16:9 → 2,39:1: Die Balken fahren mit dem ersten Einsatz langsam ein und bleiben. */
export const Balken: React.FC<{ von: number; bis: number }> = ({ von, bis }) => {
  const s = useCurrentFrame() / useVideoConfig().fps;
  const h = interpolate(s, [von, bis], [0, (bild.hoehe - bild.kino) / 2], { easing: weich, extrapolateLeft: "clamp", extrapolateRight: "clamp" });
  const b: React.CSSProperties = { position: "absolute", left: 0, right: 0, height: h, backgroundColor: farbe.schwarz };
  return (<AbsoluteFill><div style={{ ...b, top: 0 }} /><div style={{ ...b, bottom: 0 }} /></AbsoluteFill>);
};
