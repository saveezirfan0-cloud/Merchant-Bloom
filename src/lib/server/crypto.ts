import "server-only";
import { createCipheriv, createDecipheriv, createHash, randomBytes, randomInt, timingSafeEqual } from "node:crypto";

export const sha256 = (v: string | Buffer | Uint8Array) => createHash("sha256").update(v).digest("hex");
export const newToken = () => randomBytes(32).toString("base64url");
export const newCode = () => String(randomInt(0, 1_000_000)).padStart(6, "0");

export function safeEqual(a: string, b: string) {
  const x = createHash("sha256").update(a).digest(), y = createHash("sha256").update(b).digest();
  return timingSafeEqual(x, y);
}

/**
 * Vault encryption: AES-256-GCM with a key that exists only in the server's
 * environment. The database holds ciphertext, so a database copy alone cannot
 * open a file. VAULT_ENCRYPTION_KEY = 32 random bytes, base64.
 * To rotate: put the old key in VAULT_PREVIOUS_KEYS (comma-separated).
 */
function keys(): { id: string; key: Buffer }[] {
  return [process.env.VAULT_ENCRYPTION_KEY, ...(process.env.VAULT_PREVIOUS_KEYS ?? "").split(",")]
    .filter((v): v is string => Boolean(v?.trim()))
    .map((v) => {
      const key = Buffer.from(v.trim(), "base64");
      if (key.length !== 32) throw new Error("VAULT_ENCRYPTION_KEY must be 32 random bytes in base64 (openssl rand -base64 32).");
      return { id: sha256(key).slice(0, 12), key };
    });
}
export const vaultReady = () => Boolean(process.env.VAULT_ENCRYPTION_KEY);

export type VaultBlob = { key_id: string; iv: string; tag: string; ciphertext: string };

export function encryptBlob(data: Uint8Array): VaultBlob {
  const current = keys()[0];
  if (!current) throw new Error("The vault is not set up yet: add VAULT_ENCRYPTION_KEY on the server.");
  const iv = randomBytes(12);
  const c = createCipheriv("aes-256-gcm", current.key, iv);
  const ciphertext = Buffer.concat([c.update(data), c.final()]);
  return { key_id: current.id, iv: iv.toString("base64"), tag: c.getAuthTag().toString("base64"), ciphertext: ciphertext.toString("base64") };
}

export function decryptBlob(b: VaultBlob): Buffer {
  const k = keys().find((x) => x.id === b.key_id);
  if (!k) throw new Error("This file was encrypted with a key that is not configured.");
  const d = createDecipheriv("aes-256-gcm", k.key, Buffer.from(b.iv, "base64"));
  d.setAuthTag(Buffer.from(b.tag, "base64"));
  return Buffer.concat([d.update(Buffer.from(b.ciphertext, "base64")), d.final()]);
}

/** What a file really is, from its first bytes (never from its name or the browser's claim). */
export function sniff(b: Uint8Array): string | null {
  const s = Buffer.from(b.subarray(0, 8));
  if (s.subarray(0, 5).toString("latin1") === "%PDF-") return "application/pdf";
  if (s[0] === 0x89 && s.subarray(1, 4).toString("latin1") === "PNG") return "image/png";
  if (s[0] === 0xff && s[1] === 0xd8 && s[2] === 0xff) return "image/jpeg";
  return null;
}
