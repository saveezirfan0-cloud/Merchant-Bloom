import "server-only";
import { inflateSync } from "node:zlib";
import { sniff } from "./crypto";

const MAX_W = 2000, MAX_H = 1000; // the signature area is 600 by 160
// What browsers write. Text and animation parts are refused: the PDF library can hang or fill the memory on a broken one.
const PARTS = ["IHDR", "IDAT", "IEND", "sRGB", "gAMA", "cHRM", "pHYs", "iCCP", "eXIf", "sBIT", "cICP"];

/**
 * A drawn signature exactly as a browser's canvas writes it: one PNG of a sensible size that really unpacks to that size.
 * Checked before anything is signed, because a picture that cannot be opened, or fills the memory, can never be sealed.
 */
export function drawnOk(signature: string): boolean {
  const m = signature.length <= 400_000 && /^data:image\/png;base64,([A-Za-z0-9+/=]{100,})$/.exec(signature);
  if (!m) return false;
  const b = Buffer.from(m[1], "base64"), data: Buffer[] = [];
  if (sniff(b) !== "image/png") return false;
  let size = 0, done = false;
  for (let at = 8; at + 12 <= b.length && !done;) {
    const n = b.readUInt32BE(at), type = b.toString("latin1", at + 4, at + 8), body = b.subarray(at + 8, at + 8 + n);
    if (body.length !== n || !PARTS.includes(type) || (type === "IHDR") !== (at === 8)) return false;
    if (type === "IHDR") {
      if (n !== 13) return false;
      const w = body.readUInt32BE(0), h = body.readUInt32BE(4), channels = { 2: 3, 6: 4 }[body[9]];
      if (!w || !h || w > MAX_W || h > MAX_H || body[8] !== 8 || !channels || body[12] !== 0) return false;
      size = (w * channels + 1) * h;
    }
    if (type === "IDAT") data.push(body);
    done = type === "IEND"; at += n + 12;
  }
  try { return done && inflateSync(Buffer.concat(data), { maxOutputLength: size }).length === size; } catch { return false; }
}
