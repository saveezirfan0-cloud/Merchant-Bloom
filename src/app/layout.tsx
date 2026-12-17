import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: { default: "Merchant Bloom CRM", template: "%s · Merchant Bloom CRM" },
  description: "Merchant, ISO partner and residual management",
  robots: { index: false, follow: false },
};

export default function RootLayout({ children }: Readonly<{ children: React.ReactNode }>) {
  return (
    <html lang="en">
      <body className="min-h-screen font-sans">{children}</body>
    </html>
  );
}
