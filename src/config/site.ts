export const siteConfig = {
  name: "Beemy Flourish Farm Enterprise",
  shortName: "Beemy Flourish",
  abbreviation: "BFF",

  description:
    "A modern agricultural enterprise committed to quality livestock, poultry, crop production and sustainable farming.",

  url: process.env.NEXT_PUBLIC_APP_URL || "http://localhost:3000",

  currency: "NGN",
  locale: "en-NG",
  timezone: "Africa/Lagos",

  theme: {
    primary: "#14532D",
    secondary: "#0B3D0B",
    accent: "#D4AF37",
    cream: "#FAF7EF",
    white: "#FFFFFF",
  },

  departments: [
    {
      name: "Piggery",
      code: "PIGGERY",
      slug: "piggery",
    },
    {
      name: "Poultry",
      code: "POULTRY",
      slug: "poultry",
    },
    {
      name: "Crop Production",
      code: "CROP",
      slug: "crop-production",
    },
  ],
} as const;
