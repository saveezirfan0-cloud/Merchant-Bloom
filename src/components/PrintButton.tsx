"use client";
import { button } from "@/components/ui";

export function PrintButton({ label = "Print / save as PDF" }: { label?: string }) {
  return <button type="button" onClick={() => window.print()} className={button("primary")}>{label}</button>;
}
