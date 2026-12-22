/** The API returns at most 1,000 rows a call. This reads every page, so an export is never cut short without saying so. */
export async function allRows<T>(page: (from: number, to: number) => PromiseLike<{ data: unknown; error: { message: string } | null }>, max = 100_000): Promise<{ data: T[]; error: string | null }> {
  const out: T[] = [];
  for (let from = 0; from < max; from += 1000) {
    const { data, error } = await page(from, from + 999);
    if (error) return { data: [], error: error.message };
    const rows = (data ?? []) as T[]; out.push(...rows);
    if (rows.length < 1000) return { data: out, error: null };
  }
  return { data: [], error: `More than ${max.toLocaleString("en-US")} rows. Choose a shorter range.` };
}
