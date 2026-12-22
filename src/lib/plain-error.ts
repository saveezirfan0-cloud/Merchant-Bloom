/** Database refusals in everyday words. Messages written for people pass through unchanged. */
export const plainError = (e?: string) =>
  e && /row-level security|permission denied for/i.test(e) ? "You do not have permission to do this. Ask the owner if you need it." : e;
