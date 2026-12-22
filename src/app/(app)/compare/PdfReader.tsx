"use client";
import { useState } from "react";
import { Alert, button, input, label } from "@/components/ui";
import { findFields } from "@/lib/pdf-fields";
import { savePdf } from "./actions";

/** Reads a PDF inside the browser. Scanned pages go through local text recognition; nothing is uploaded. */
export function PdfReader({ previous }: { previous: { id: string; file_name: string }[] }) {
  const [status, setStatus] = useState(""), [error, setError] = useState("");
  async function run(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault(); setError("");
    const fd = new FormData(e.currentTarget), file = fd.get("file") as File;
    if (!file?.size) return;
    if (file.size > 20_000_000) { setError("Use a PDF under 20 MB."); return; }
    try {
      setStatus("Reading the PDF…");
      const buf = await file.arrayBuffer();
      const sha256 = [...new Uint8Array(await crypto.subtle.digest("SHA-256", buf))].map((b) => b.toString(16).padStart(2, "0")).join("");
      const pdfjs = await import("pdfjs-dist"); pdfjs.GlobalWorkerOptions.workerSrc = "/ocr/pdf.worker.min.mjs";
      const pdf = await pdfjs.getDocument({ data: buf }).promise;
      if (pdf.numPages > 60) throw new Error("Use a PDF of up to 60 pages.");
      const pages: string[] = []; let usedOcr = false; let worker: import("tesseract.js").Worker | null = null;
      for (let i = 1; i <= pdf.numPages; i++) {
        const page = await pdf.getPage(i), tc = await page.getTextContent();
        let text = tc.items.map((t) => ("str" in t ? t.str + (t.hasEOL ? "\n" : " ") : "")).join("");
        if (text.replace(/\s/g, "").length < 25) {
          setStatus(`Page ${i} of ${pdf.numPages} is a scan. Recognizing the text…`); usedOcr = true;
          if (!worker) worker = await (await import("tesseract.js")).createWorker("eng", 1, { workerPath: "/ocr/worker.min.js", corePath: "/ocr", langPath: "/ocr", workerBlobURL: false });
          const vp = page.getViewport({ scale: 2 }), canvas = document.createElement("canvas"); canvas.width = vp.width; canvas.height = vp.height;
          await page.render({ canvas, viewport: vp }).promise;
          text = (await worker.recognize(canvas)).data.text;
        }
        pages.push(text);
      }
      await worker?.terminate();
      const { fields, missing } = findFields(pages);
      setStatus("Saving what was found…");
      const r = await savePdf({ file_name: file.name, sha256, pages: pdf.numPages, used_ocr: usedOcr, fields, missing, supersedes: String(fd.get("supersedes") ?? "") || null });
      if (r?.error) throw new Error(r.error);
    } catch (x) { if (x instanceof Error && /NEXT_REDIRECT/.test(x.message)) throw x; setError(x instanceof Error ? x.message : "This PDF could not be read."); setStatus(""); }
  }
  return (
    <form onSubmit={run} className="space-y-3">
      <label className="block"><span className={label}>Schedule PDF</span><input type="file" name="file" accept="application/pdf" required className="block w-full text-sm" /></label>
      {previous.length > 0 && <label className="block"><span className={label}>Replaces</span><select name="supersedes" className={input}><option value="">Nothing, this is a new schedule</option>{previous.map((p) => <option key={p.id} value={p.id}>{p.file_name}</option>)}</select></label>}
      <button disabled={Boolean(status)} className={button("secondary")}>{status || "Read the PDF"}</button>
      {error && <Alert tone="red">{error}</Alert>}
    </form>
  );
}
