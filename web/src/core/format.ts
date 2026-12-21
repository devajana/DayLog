/** Live timer: "0:00:09", "1:02:03". Negative shows as zero. */
export function clock(seconds: number): string {
  const s = Math.max(0, Math.floor(seconds));
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${Math.floor(s / 3600)}:${pad(Math.floor(s / 60) % 60)}:${pad(s % 60)}`;
}

/** Totals: "0m", "12m", "1h", "1h 25m". Seconds are dropped. */
export function short(seconds: number): string {
  const m = Math.floor(Math.max(0, seconds) / 60);
  const h = Math.floor(m / 60);
  if (h === 0) return `${m}m`;
  return m % 60 === 0 ? `${h}h` : `${h}h ${m % 60}m`;
}

/** Trims a name and checks 1...max characters; returns the clean name or an error message. */
export function cleanName(raw: string, max: number): { name: string } | { error: string } {
  const name = raw.trim().replace(/\s+/g, ' ');
  if (!name) return { error: 'Please enter a name.' };
  if ([...name].length > max) return { error: `Names can be at most ${max} characters.` };
  return { name };
}

/** Case-insensitive (A to Z) comparison key for unique names. */
export const nameKey = (s: string) => s.toLowerCase();
