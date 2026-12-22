/** A comma only groups thousands, so "12,50" and "1.234,56" are refused, not guessed. The file reader (parseMoney) has the same rule. */
export const toNumber = (text: string): number | null => {
  const s = text.replace(/[$\s]/g, "");
  return /^-?(\d+|\d{1,3}(,\d{3})+|(?=\.\d))(\.\d*)?$/.test(s) ? Number(s.replace(/,/g, "")) : null;
};
