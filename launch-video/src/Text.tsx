import React from "react";
import { AbsoluteFill, interpolate, useCurrentFrame, useVideoConfig } from "remotion";
import { bild, blende, farbe, rand, schrift, weich } from "./tokens";

/** Eine Aussage, ruhig ein- und ausgeblendet. */
export const Satz: React.FC<{ children: string; von: number; bis: number; ort?: "links" | "mitte" | "unten"; groesse?: number }> = ({
  children, von, bis, ort = "links", groesse = schrift.mittel,
}) => {
  const s = useCurrentFrame() / useVideoConfig().fps;
  const o = interpolate(s, [von, von + blende, bis - blende, bis], [0, 1, 1, 0], { easing: weich, extrapolateLeft: "clamp", extrapolateRight: "clamp" });
  const stil: React.CSSProperties =
    ort === "links" ? { justifyContent: "center", alignItems: "flex-start", paddingLeft: rand }
    : ort === "unten" ? { justifyContent: "flex-end", alignItems: "center", paddingBottom: (bild.hoehe - bild.kino) / 2 + 64 }
    : { justifyContent: "center", alignItems: "center" };
  return (
    <AbsoluteFill style={stil}>
      <div style={{ opacity: o, fontFamily: schrift.familie, fontWeight: schrift.schnittStark, fontSize: groesse, letterSpacing: schrift.enger, lineHeight: 1.15, color: farbe.text, whiteSpace: "pre-line" }}>
        {children}
      </div>
    </AbsoluteFill>
  );
};
