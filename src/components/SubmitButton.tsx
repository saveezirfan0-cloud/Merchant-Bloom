"use client";
import { useFormStatus } from "react-dom";
import { button } from "@/components/ui";
import type { ReactNode } from "react";

export function SubmitButton({ children, pendingText = "Saving…", variant = "primary", className, name, value }: {
  children: ReactNode; pendingText?: string; variant?: "primary" | "secondary" | "danger" | "ghost"; className?: string; name?: string; value?: string;
}) {
  const { pending } = useFormStatus();
  return (
    <button type="submit" disabled={pending} className={button(variant, className)} name={name} value={value}>
      {pending ? pendingText : children}
    </button>
  );
}
