// Puts the PDF reader and OCR files where the browser can load them from this site (no CDN, no cloud OCR).
import { cpSync, mkdirSync } from "node:fs";
mkdirSync("public/ocr", { recursive: true });
const from = { "pdf.worker.min.mjs": "pdfjs-dist/build/pdf.worker.min.mjs", "worker.min.js": "tesseract.js/dist/worker.min.js",
  "eng.traineddata.gz": "@tesseract.js-data/eng/4.0.0_best_int/eng.traineddata.gz",
  ...Object.fromEntries(["lstm", "simd-lstm", "relaxedsimd-lstm"].flatMap((v) => [`tesseract-core-${v}.wasm.js`, `tesseract-core-${v}.js`, `tesseract-core-${v}.wasm`].map((f) => [f, `tesseract.js-core/${f}`]))) };
for (const [to, src] of Object.entries(from)) cpSync(`node_modules/${src}`, `public/ocr/${to}`);
