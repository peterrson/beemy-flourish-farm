import type { MetadataRoute } from "next";
export default function manifest(): MetadataRoute.Manifest {
  return {
    name: "Beemy Flourish Farm Enterprise",
    short_name: "Beemy Flourish",
    start_url: "/",
    display: "standalone",
    background_color: "#faf7ef",
    theme_color: "#14532d",
    icons: [
      { src: "/icons/beemy-192.png", sizes: "192x192", type: "image/png" },
      { src: "/icons/beemy-512.png", sizes: "512x512", type: "image/png" },
    ],
  };
}
