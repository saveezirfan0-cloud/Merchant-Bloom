const COMMON = ["password", "123456", "qwerty", "letmein", "welcome", "merchant", "bloom"];
/** Why a new password is refused, or null. */
export function passwordProblem(password: string, confirm: string, email: string): string | null {
  if (password.length < 12) return "Use at least 12 characters.";
  if (password.length > 128) return "Use at most 128 characters.";
  if (password !== confirm) return "The two passwords don't match.";
  const lower = password.toLowerCase(), name = email.split("@")[0].toLowerCase();
  return COMMON.some((w) => lower.includes(w)) || (name.length > 2 && lower.includes(name)) ? "Avoid common words and your email name in the password." : null;
}
