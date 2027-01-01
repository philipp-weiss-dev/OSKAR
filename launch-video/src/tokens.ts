import { Easing } from "remotion";

/** Alle Maße und Farben des Films. Farben und Radien stammen aus der App (RootView.swift). */
export const bild = { breite: 1920, hoehe: 1080, fps: 60, kino: 804 } as const;
export const raster = 8;
export const rand = raster * 15; // 120 px
export const farbe = {
  flaeche: "#08090b",
  schwarz: "#000000",
  text: "rgba(255,255,255,0.92)",
  leise: "rgba(255,255,255,0.56)",
  akzent: "#59a6ff", // RootView.accent
  kante: "rgba(255,255,255,0.10)",
} as const;
export const schrift = {
  familie: "Oskar Rund",
  gross: 96,
  mittel: 56,
  klein: 40,
  schnittStark: 600,
  schnittLeicht: 400,
  enger: "-0.02em",
} as const;
export const radius = raster * 2;
export const schatten = "0 48px 120px rgba(0,0,0,0.5)";
/** Ein Easing für alles: sanfter Anlauf, sanfter Auslauf, kein Überschwingen. */
export const weich = Easing.bezier(0.45, 0, 0.15, 1);
export const blende = 0.5; // Sekunden für Texte
