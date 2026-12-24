/** Removes tax IDs, card and bank numbers, and similar secrets before any text leaves the CRM. */
export function redact(text: string): string {
  return text
    .replace(/\b\d{3}[- .]\d{2}[- .]\d{4}\b/g, "[SSN removed]")
    .replace(/\b\d{2}-\d{7}\b/g, "[EIN removed]")
    .replace(/\b(?:\d[ -]?){13,19}\b/g, "[card number removed]")
    .replace(/\b((?:ssn|ein|tin|tax id|routing|aba|account(?: number| no\.?| #)?|acct|iban|card|cvv|cvc|pin|password|passcode)\b[^\d\n]{0,20})\d[\d -]{2,}/gi, "$1[number removed]")
    .replace(/\b\d{9}\b/g, "[9-digit number removed]")
    .replace(/\b[A-Z]{2}\d{2}[A-Z0-9]{11,30}\b/g, "[IBAN removed]");
}
