import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: {
    default: "Beemy Flourish Farm Enterprise",
    template: "%s | Beemy Flourish Farm",
  },
  description:
    "A modern agricultural enterprise committed to quality livestock, poultry, crop production and sustainable farming.",
  applicationName: "Beemy Flourish Farm Enterprise",
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="en">
      <body className="antialiased">{children}</body>
    </html>
  );
}
