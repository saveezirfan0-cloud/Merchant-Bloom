import "server-only";
import { PDFDocument, StandardFonts, rgb, type PDFFont } from "pdf-lib";

export type SealInput = {
  ref: string; title: string; body: string; bodySha256: string; templateVersion: number;
  signerName: string; signerLegalName: string; signerEmail: string; typedEmail: string;
  signatureKind: "typed" | "drawn"; signature: string; signedAt: string; signedIp: string; signedAgent: string;
  events: { event: string; detail: string | null; ip: string | null; created_at: string }[];
};

// The standard PDF fonts cover Latin text only; anything else becomes "?" instead of failing.
const clean = (font: PDFFont, s: string) => {
  const map: Record<string, string> = { "“": '"', "”": '"', "‘": "'", "’": "'", "–": "-", "—": "-", "…": "...", "\t": "    ", "\u00a0": " " };
  return [...s].map((c) => map[c] ?? c).join("").split("").map((c) => { try { font.encodeText(c); return c; } catch { return "?"; } }).join("");
};

function wrap(font: PDFFont, text: string, size: number, width: number) {
  const out = [clean(font, text)];
  return out.flatMap((p) => {
    const lines: string[] = []; let cur = "";
    for (const w of p.split(" ")) {
      const next = cur ? `${cur} ${w}` : w;
      if (font.widthOfTextAtSize(next, size) <= width || !cur) cur = next; else { lines.push(cur); cur = w; }
    }
    return [...lines, cur];
  });
}

/** The agreement, the signature and a certificate page, as one PDF. */
export async function buildSealedPdf(x: SealInput): Promise<Uint8Array> {
  const pdf = await PDFDocument.create();
  pdf.setTitle(`${x.ref} ${x.title}`); pdf.setProducer("Merchant Bloom CRM"); pdf.setCreationDate(new Date(x.signedAt));
  const font = await pdf.embedFont(StandardFonts.Helvetica), bold = await pdf.embedFont(StandardFonts.HelveticaBold), script = await pdf.embedFont(StandardFonts.TimesRomanItalic);
  const W = 612, H = 792, M = 56;
  let page = pdf.addPage([W, H]), y = H - M;
  const line = (t: string, f = font, size = 10.5, gap = 4.5) => {
    if (y < M + 30) { page = pdf.addPage([W, H]); y = H - M; }
    page.drawText(t, { x: M, y: y - size, size, font: f, color: rgb(0.1, 0.13, 0.2) }); y -= size + gap;
  };
  const text = (t: string, f = font, size = 10.5) => { for (const p of t.replace(/\r/g, "").split("\n")) for (const l of wrap(f, p, size, W - 2 * M)) line(l, f, size); };

  text(x.title, bold, 16); y -= 8;
  text(x.body); y -= 20;
  if (y < M + 130) { page = pdf.addPage([W, H]); y = H - M; }
  line("Signed", bold, 11);
  if (x.signatureKind === "drawn" && x.signature.startsWith("data:image/png;base64,")) {
    const img = await pdf.embedPng(Buffer.from(x.signature.slice(22), "base64"));
    const s = Math.min(220 / img.width, 70 / img.height, 1);
    page.drawImage(img, { x: M, y: y - img.height * s, width: img.width * s, height: img.height * s }); y -= img.height * s + 6;
  } else line(clean(script, x.signature), script, 24, 8);
  text(`${x.signerName}, for ${x.signerLegalName}\n${x.signedAt}`);

  page = pdf.addPage([W, H]); y = H - M;
  line("Certificate of completion", bold, 16, 12);
  for (const [k, v] of [["Reference", x.ref], ["Agreement", `${x.title} (template version ${x.templateVersion})`], ["Text SHA-256", x.bodySha256],
    ["Signer", `${x.signerName}, ${x.signerLegalName}`], ["E-mail, verified by one-time code", x.signerEmail],
    ...(x.typedEmail && x.typedEmail !== x.signerEmail ? [["E-mail typed by the signer, not verified", x.typedEmail]] as const : []), ["Signed at (UTC)", x.signedAt],
    ["IP address", x.signedIp || "not recorded"], ["Browser", x.signedAgent || "not recorded"],
    ["Consent", "The signer agreed to sign electronically and to receive this record electronically."]] as const) {
    line(k, bold, 9, 2); text(v, font, 9.5); y -= 5;
  }
  y -= 6; line("History (UTC)", bold, 11, 6);
  for (const e of x.events) text(`${e.created_at.slice(0, 19).replace("T", " ")}  ${e.event.replace(/_/g, " ")}${e.detail ? ` - ${e.detail}` : ""}${e.ip ? ` (${e.ip})` : ""}`, font, 8.5);
  pdf.getPages().forEach((p, i, a) => p.drawText(`${x.ref} - page ${i + 1} of ${a.length}`, { x: M, y: 28, size: 8, font, color: rgb(0.45, 0.5, 0.57) }));
  return pdf.save();
}
