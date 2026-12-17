import Link from "next/link";
import { button } from "@/components/ui";

export default function NotFound() {
  return (
    <div className="flex min-h-[60vh] flex-col items-center justify-center text-center">
      <div className="text-sm font-semibold text-emerald-700">404</div>
      <h1 className="mt-2 text-2xl font-semibold text-slate-900">Record not found</h1>
      <p className="mt-2 max-w-md text-sm text-slate-500">
        This record doesn&apos;t exist, or your account doesn&apos;t have access to it.
      </p>
      <Link href="/dashboard" className={button("secondary", "mt-6")}>Back to dashboard</Link>
    </div>
  );
}
