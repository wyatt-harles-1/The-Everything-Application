// PWA web manifest (served by Next at /manifest.webmanifest; Next auto-links it
// when this file exists). Makes Kosmos installable on mobile + desktop.

import type { MetadataRoute } from "next";

export default function manifest(): MetadataRoute.Manifest {
  return {
    name: "Kosmos",
    short_name: "Kosmos",
    description: "Your whole life, in one place.",
    start_url: "/",
    scope: "/",
    display: "standalone",
    // The light theme's background (--bg), so the opening screen is light too.
    background_color: "#f6f6f4",
    theme_color: "#f6f6f4",
    icons: [
      {
        src: "/icons/icon-512.png",
        sizes: "512x512",
        type: "image/png",
        purpose: "any",
      },
      {
        src: "/icons/icon-maskable-512.png",
        sizes: "512x512",
        type: "image/png",
        purpose: "maskable",
      },
    ],
  };
}
