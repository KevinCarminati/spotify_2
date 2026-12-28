// Contas de "Seu som", a partir do histórico. As mesmas regras estão em celular/lib/core/month.dart.
import { artistsOf } from "./Artists";
import { plain, type Track } from "./store";

export type Heard = { track: string; at: number; secs: number; title: string; artist: string };
/** `new`: músicas tocadas pela primeira vez no mês; `oldest`: quando o histórico começou */
export type Span = { plays: Heard[]; new: string[]; oldest: number | null };
export type Song = { key: string; track?: Track; title: string; artist: string; count: number; secs: number };
export type Artist = { key: string; name: string; secs: number; song: Song };
/** posições ganhas (+) ou perdidas (-) desde o mês anterior; "new" = não apareceu nele; null = sem mês anterior */
export type Move = number | "new" | null;

export const MONTHS = ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro"];
/** Começo do mês, em segundos. `m` pode passar de 0 a 11: vira o ano sozinho. */
export const startOf = (y: number, m: number) => new Date(y, m, 1).getTime() / 1000;
export const time = (secs: number) => {
  const m = Math.round(secs / 60);
  return m < 60 ? `${m} min` : `${Math.floor(m / 60)} h${m % 60 ? ` ${String(m % 60).padStart(2, "0")}` : ""}`;
};

/** O nome certo é o de agora; o guardado só serve para as músicas que não existem mais. */
export function rank(plays: Heard[], tracks: Map<string, Track>, names: Map<string, Track>) {
  const songs = new Map<string, Song>();
  const artists = new Map<string, Omit<Artist, "song"> & { songs: Map<Song, number> }>();
  for (const p of plays) {
    const track = tracks.get(p.track) ?? names.get(nameKey(p));
    const { title, artist } = track ?? p;
    const key = track?.id ?? nameKey(p);
    let s = songs.get(key);
    if (!s) songs.set(key, (s = { key, track, title, artist, count: 0, secs: 0 }));
    s.count++;
    s.secs += p.secs;
    for (const a of artistsOf(artist)) {
      let x = artists.get(a.key);
      if (!x) artists.set(a.key, (x = { ...a, secs: 0, songs: new Map() }));
      x.secs += p.secs; // numa parceria, conta inteiro para cada um
      x.songs.set(s, (x.songs.get(s) ?? 0) + 1);
    }
  }
  const top = [...artists.values()].sort((a, b) => b.secs - a.secs || a.key.localeCompare(b.key));
  return {
    songs: [...songs.values()].sort((a, b) => b.count - a.count || b.secs - a.secs || a.key.localeCompare(b.key)),
    artists: top.map(({ songs, ...a }): Artist => ({ ...a, song: [...songs].sort((x, y) => y[1] - x[1])[0][0] })),
  };
}
export const nameKey = (t: { artist: string; title: string }) => plain(`${t.artist}|${t.title}`);

export function month(span: Span, y: number, m: number, tracks: Map<string, Track>) {
  const names = new Map([...tracks.values()].map((t) => [nameKey(t), t]));
  const from = startOf(y, m);
  const now = span.plays.filter((p) => p.at >= from);
  const before = span.plays.filter((p) => p.at < from);
  const { songs, artists } = rank(now, tracks, names);
  const old = rank(before, tracks, names);
  const move = (list: { key: string }[], key: string, i: number): Move => {
    if (!before.length) return null;
    const j = list.findIndex((x) => x.key === key);
    return j < 0 ? "new" : j - i;
  };
  const days: number[] = Array(new Date(y, m + 1, 0).getDate()).fill(0);
  const hours: number[] = Array(24).fill(0);
  for (const p of now) {
    const d = new Date(p.at * 1000);
    days[d.getDate() - 1] += p.secs;
    hours[d.getHours()] += p.secs;
  }
  let run = 0, streak = 0;
  for (const d of days) streak = Math.max(streak, (run = d ? run + 1 : 0));
  const sum = (l: Heard[]) => l.reduce((n, p) => n + p.secs, 0);
  // nos primeiros meses de histórico, tudo parece novidade
  const known = span.oldest !== null && span.oldest < from - 60 * 86400;
  const fresh = new Set(span.new);
  return {
    total: sum(now), previous: before.length ? sum(before) : null, days, streak, songs, artists,
    best: days.indexOf(Math.max(...days)), hour: hours.indexOf(Math.max(...hours)),
    met: known ? songs.find((s) => s.track && fresh.has(s.track.id)) : undefined,
    artistMove: (a: Artist, i: number) => move(old.artists, a.key, i), songMove: (s: Song, i: number) => move(old.songs, s.key, i),
    stays: old.artists.length > 0 && old.artists[0].key === artists[0]?.key,
  };
}
