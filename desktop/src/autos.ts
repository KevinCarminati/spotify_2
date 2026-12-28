// Listas que se montam sozinhas a partir do histórico. As mesmas regras estão em celular/lib/core/autos.dart.
import { invoke } from "@tauri-apps/api/core";
import { useEffect } from "react";
import { everySong } from "./Artists";
import { library, plain, state, usePart, useValue, value } from "./store";

export type Kind = "top" | "new" | "old";
/** `notes`: o que aparece no lugar da duração ("12 vezes", "há 4 meses") */
export type Auto = { ids: string[]; notes?: Map<string, string> };
type Stat = { track: string; title: string; artist: string; recent: number; secs: number; total: number; last: number };
type Stats = { songs: Stat[]; oldest: number | null };

export const DAYS = 30; // "Mais ouvidas" olha para estes últimos dias
const TOP = 50;
const RECENT = 20;
const FORGOT = 90; // dias sem tocar
const OFTEN = 3; // vezes, para contar como "já ouviu bastante"
const DAY = 86400;

export const KINDS: { kind: Kind; name: string; rule: string }[] = [
  { kind: "top", name: "Mais ouvidas", rule: `As ${TOP} que você mais tocou nos últimos ${DAYS} dias, no PC e no celular.` },
  { kind: "new", name: "Nunca tocadas", rule: "As que ainda não tocaram desde que o histórico começou. As mais antigas na biblioteca vêm primeiro." },
  { kind: "old", name: "Esquecidas", rule: "As que você já ouviu bastante e não tocam há mais de 3 meses." },
];
export const autos = value<(Record<Kind, Auto> & { oldest: number | null; /** as últimas ouvidas, sem repetir */ recent: string[] }) | null>(null);
export const autoOf = (view: string) => KINDS.find((k) => view === `auto:${k.kind}`);

const times = (n: number) => `${n} ${n === 1 ? "vez" : "vezes"}`;

function build({ songs, oldest }: Stats, lib: ReturnType<typeof library.get>, now: number) {
  const all = everySong(lib);
  const nameKey = (t: { artist: string; title: string }) => plain(`${t.artist}|${t.title}`);
  const names = new Map(all.map((t) => [nameKey(t), t.id]));
  // a música que mudou de ID é a mesma: junta pelo nome
  const heard = new Map<string, Omit<Stat, "track" | "title" | "artist">>();
  for (const s of songs) {
    const id = lib.tracks.has(s.track) ? s.track : names.get(nameKey(s));
    if (!id) continue;
    const h = heard.get(id);
    if (!h) heard.set(id, { recent: s.recent, secs: s.secs, total: s.total, last: s.last });
    else heard.set(id, { recent: h.recent + s.recent, secs: h.secs + s.secs, total: h.total + s.total, last: Math.max(h.last, s.last) });
  }
  const here = all.filter((t) => !t.missing).map((t) => t.id);
  const known = here.filter((id) => heard.has(id)).map((id) => ({ id, ...heard.get(id)! }));
  const top = known.filter((h) => h.recent).sort((a, b) => b.recent - a.recent || b.secs - a.secs).slice(0, TOP);
  const old = known.filter((h) => h.total >= OFTEN && h.last < now - FORGOT * DAY).sort((a, b) => a.last - b.last);
  return {
    oldest,
    recent: [...known].sort((a, b) => b.last - a.last).slice(0, RECENT).map((h) => h.id),
    top: { ids: top.map((h) => h.id), notes: new Map(top.map((h) => [h.id, times(h.recent)])) },
    new: { ids: here.filter((id) => !heard.has(id)).reverse() },
    old: { ids: old.map((h) => h.id), notes: new Map(old.map((h) => [h.id, `há ${Math.floor((now - h.last) / DAY / 30)} meses`])) },
  };
}

/** Mantém as listas em dia enquanto o app está aberto. */
export function useAutos() {
  const lib = useValue(library);
  const playing = usePart(state, (s) => s.id);
  useEffect(() => {
    if (!lib.ready) return;
    let live = true;
    // a música que acabou ainda está sendo gravada, e a biblioteca muda várias vezes seguidas ao abrir
    const t = setTimeout(() => {
      const now = Date.now() / 1000;
      invoke<Stats>("heard_stats", { since: now - DAYS * DAY }).then((s) => live && autos.set(build(s, lib, now)), () => {});
    }, autos.get() ? 800 : 0);
    return () => {
      live = false;
      clearTimeout(t);
    };
  }, [lib, playing]);
}

/** Por que a lista está vazia. */
export function emptyText(kind: Kind) {
  if (kind === "top") return "Ouça uma música por mais de 30 segundos e ela aparece aqui.";
  if (kind === "new") return "Você já tocou tudo. Hora de adicionar músicas.";
  const from = ((autos.get()?.oldest ?? Date.now() / 1000) + FORGOT * DAY) * 1000;
  return from > Date.now()
    ? `Nada esquecido por enquanto. A lista precisa de 3 meses de histórico: pode começar a encher em ${new Date(from).toLocaleDateString("pt-BR", { month: "long", year: "numeric" })}.`
    : "Nada esquecido por enquanto.";
}
/** "Mais ouvidas (dez. de 2026)" */
export const savedName = (name: string) => `${name} (${new Date().toLocaleDateString("pt-BR", { month: "short", year: "numeric" })})`;
