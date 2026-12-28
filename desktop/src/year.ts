// Contas da retrospectiva, a partir do histórico do ano. As mesmas regras valem para o celular.
import { artistsOf } from "./Artists";
import { nameKey, rank, startOf, type Song, type Span } from "./month";
import type { Track } from "./store";

/** a retrospectiva precisa de um mínimo de histórico: começado até 1º de outubro */
const LATEST = 9;
const FORGOTTEN = 30; // dias sem tocar para a música contar como esquecida
export const WEEKS = 52;

/** O ano que está em destaque: o que acabou, durante janeiro. `VITE_ANO`: só na cópia de demonstração. */
export const fresh = () => (import.meta.env.VITE_ANO ? Number(import.meta.env.VITE_ANO) : new Date().getMonth() === 0 ? new Date().getFullYear() - 1 : null);
export const top = (v: number[]) => v.indexOf(Math.max(...v));

export function yearOf(span: Span, y: number, tracks: Map<string, Track>) {
  if (span.oldest === null || span.oldest >= startOf(y, LATEST)) return null;
  const names = new Map([...tracks.values()].map((t) => [nameKey(t), t]));
  const from = startOf(y, 0);
  const plays = span.plays.filter((p) => p.at >= from).map((p) => {
    const track = tracks.get(p.track) ?? names.get(nameKey(p));
    const d = new Date(p.at * 1000);
    return { at: p.at, secs: p.secs, song: track?.id ?? nameKey(p), artists: artistsOf((track ?? p).artist).map((a) => a.key), month: d.getMonth(), hour: d.getHours() };
  });
  const { songs, artists } = rank(span.plays.filter((p) => p.at >= from), tracks, names);
  if (!songs.length || !artists.length) return null;
  const months: number[] = Array(12).fill(0);
  const hours: number[] = Array(24).fill(0);
  const each = new Map(artists.slice(0, 5).map((a) => [a.key, Array(12).fill(0) as number[]]));
  const times = new Map<string, number[]>(); // quando cada música tocou, em ordem
  for (const p of plays) {
    months[p.month] += p.secs;
    hours[p.hour] += p.secs;
    for (const a of p.artists) if (each.has(a)) each.get(a)![p.month] += p.secs;
    const t = times.get(p.song);
    if (t) t.push(p.at);
    else times.set(p.song, [p.at]);
  }
  /** vezes em cada semana do ano */
  const weeks = (s: Song) => {
    const w: number[] = Array(WEEKS).fill(0);
    for (const at of times.get(s.key)!) w[Math.min(WEEKS - 1, Math.floor((at - from) / 604800))]++;
    return w;
  };
  let back: { song: Song; days: number; at: number; after: number } | null = null;
  for (const song of songs) {
    const t = times.get(song.key)!;
    for (let i = 1; i < t.length; i++) {
      const days = (t[i] - t[i - 1]) / 86400;
      if (days >= FORGOTTEN && days > (back?.days ?? 0)) back = { song, days, at: t[i], after: t.length - i - 1 };
    }
  }
  const total = months.reduce((a, b) => a + b, 0);
  return {
    y, total, months, hours, songs, artists: artists.slice(0, 5).map((a) => ({ ...a, months: each.get(a.key)! })),
    peak: top(months), hour: top(hours), night: hours.reduce((n, v, h) => n + (h >= 21 || h < 5 ? v : 0), 0) / total,
    first: times.get(songs[0].key)![0], weeks: weeks(songs[0]), back: back && { ...back, weeks: weeks(back.song) },
  };
}
export type Year = NonNullable<ReturnType<typeof yearOf>>;
