// Estado vindo do Rust. A interface não guarda verdade nenhuma sobre o player: manda comandos e
// desenha o que recebe.
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { useSyncExternalStore } from "react";
import type { Naming } from "./EditName";
import type { MenuAt } from "./Menu";
import type { Ask } from "./Prompt";
import type { Year } from "./year";

export type Track = {
  id: string;
  num: string;
  title: string;
  artist: string;
  duration: number;
  /** tem capa: a do arquivo ou a do álbum */
  cover: boolean;
  /** capa do álbum guardada pelo app; null se a música tem a dela */
  art: string | null;
  missing: boolean;
};
export type Album = {
  /** "file:…": só está escrito nos arquivos */
  id: string;
  name: string;
  artist: string;
  year: number | null;
  hand: boolean;
  /** tem algo que veio da internet */
  web: boolean;
  art: string | null;
  songs: { id: string; n: number | null }[];
};
export type Playlist = { id: string; name: string; favorites: boolean; tracks: string[] };
export type QueueItem = { key: number; id: string };
export type PlayerState = {
  id: string | null;
  key: number | null;
  playing: boolean;
  pos: number;
  duration: number;
  volume: number;
  muted: boolean;
  shuffle: boolean;
  repeat: "off" | "all" | "one";
  view: string;
};
type Command =
  | { cmd: "play"; ids: string[]; start: number; view: string }
  | { cmd: "playNext"; ids: string[] }
  | { cmd: "seek"; pos: number }
  | { cmd: "listen"; id: string; pos: number }
  | { cmd: "hold"; on: boolean }
  | { cmd: "volume"; value: number }
  | { cmd: "queueRemove" | "queueJump"; key: number }
  | { cmd: "toggle" | "resume" | "pause" | "next" | "prev" | "mute" | "shuffle" | "repeat" | "guestEnd" }
  | { cmd: "guest"; id: string };

/** Valor observável mínimo: só quem usa `useValue(x)` redesenha quando `x` muda. */
export function value<T>(initial: T) {
  let current = initial;
  const subs = new Set<() => void>();
  return {
    get: () => current,
    set(next: T) {
      current = next;
      subs.forEach((f) => f());
    },
    subscribe(f: () => void) {
      subs.add(f);
      return () => void subs.delete(f);
    },
  };
}
type Value<T> = ReturnType<typeof value<T>>;
export const useValue = <T,>(v: Value<T>) => useSyncExternalStore(v.subscribe, v.get);
/** Só redesenha quando a parte escolhida muda: o player avisa também a cada passo do volume. */
export const usePart = <T, R extends string | number | boolean | null>(v: Value<T>, part: (x: T) => R) =>
  useSyncExternalStore(v.subscribe, () => part(v.get()));

export const library = value({
  ready: false,
  name: "",
  folder: "",
  tracks: new Map<string, Track>(),
  order: [] as string[],
  playlists: [] as Playlist[],
});
export const state = value<PlayerState>({
  id: null, key: null, playing: false, pos: 0, duration: 0, volume: 0.7, muted: false,
  shuffle: false, repeat: "off", view: "",
});
export const queue = value({ items: [] as QueueItem[], total: 0 });
/** `undo`: true desfaz a última mudança no banco; uma função desfaz do seu jeito */
type Undo = boolean | (() => void);
export const toast = value<{ text: string; undo?: Undo }>({ text: "" });
export const menu = value<MenuAt | null>(null);
export const ask = value<Ask | null>(null);
/** música na janela "Editar nome" */
export const naming = value<Naming | null>(null);
/** celular pareado e andamento da sincronização; null = o app não pode sincronizar agora */
export type LinkInfo = {
  phone: { name: string; since: number } | null;
  last: number | null;
  progress: { step: "receive" | "send" | "lists" | "ask"; done: number; total: number } | null;
  /** clicou no PC; falta tocar no celular */
  waiting: boolean;
  /** o que mudou na última sincronização */
  summary: string[];
  /** playlists com ordem própria no celular, na última sincronização */
  orders: Record<string, string[]>;
  error: string | null;
  pending: number;
  folder: string | null;
};
export const linkInfo = value<LinkInfo | null>(null);
/** janela do QR code aberta */
export const pairing = value(false);
/** janela da sincronização: esperando o celular, ele não apareceu, ou o resumo */
export const syncing = value<"wait" | "late" | "done" | null>(null);
/** retrospectiva aberta */
export const retro = value<Year | null>(null);
/** busca global; `focus` aumenta a cada Ctrl+K, para o cursor voltar ao campo */
export const searching = value({ text: "", focus: 0 });
/** null: ainda não lidos */
export const albums = value<Album[] | null>(null);
type Found = { group: string; name: string; artist: string; year: number | null; single: boolean; art: string | null; songs: { id: string; n: number | null }[] };
export type AlbumSearch = {
  done: number;
  /** 0: nenhuma busca em andamento nem esperando a conferência */
  total: number;
  ended: boolean;
  error: string | null;
  found: Found[];
  asks: { id: string; options: Found[] }[];
  /** quantas nunca foram procuradas, e quantas já foram, sem resultado */
  fresh: number;
  again: number;
};
export const albumSearch = value<AlbumSearch | null>(null);
export const readSearch = () => invoke<AlbumSearch>("album_search").then((s) => albumSearch.set(s), () => {});
/** aumenta quando os álbuns precisam ser lidos de novo */
export const albumsAgain = value(0);
/** janela "Definir álbum" ou "Corrigir álbum" */
export const defining = value<{ tracks: Track[] } | { album: Album } | null>(null);
/** páginas abertas uma por cima da outra (artista, álbum, "Sem álbum"); por baixo fica a tela de onde se veio, como estava */
export type Over = { artist: string } | { album: string } | { loose: true } | { find: true };
export const over = value<Over[]>([]);
export const overKey = (o: Over) => ("artist" in o ? `artista:${plain(o.artist)}` : "album" in o ? `album:${o.album}` : "loose" in o ? "sem-album" : "procurar");
export function showOver(o: Over) {
  if (lyricsAt.get() === "center" || lyricsAt.get() === "full") showLyrics(null); // a letra está por cima
  const now = over.get();
  if (!now.length || overKey(now[now.length - 1]) !== overKey(o)) over.set([...now, o].slice(-8));
}
export const showArtist = (artist: string) => showOver({ artist });
export const closeOver = () => over.set(over.get().slice(0, -1));
/** onde a letra está aberta */
export type Place = "center" | "side" | "full";
export const lyricsAt = value<Place | null>(null);
/** aumenta quando a letra de uma música muda no disco */
export const lyricsVersion = value(0);
export const lyricsSearch = value<string | null>(null);
/** música aberta no editor de letra */
export const editing = value<string | null>(null);
/** `bands` e `mine`: dB por faixa; `preset` vazio = o ajuste feito à mão (`mine`) */
export type Sound = { fade: boolean; /** corte no tempo */ cut: boolean; secs: number; eq: boolean; preset: string; bands: number[]; mine: number[] | null };
export type Prefs = { lyricsSearch: "off" | "manual" | "auto"; translation: string; /** nivelar o volume */ level: boolean; sound: Sound };
export const prefs = value<Prefs>({ lyricsSearch: "manual", translation: "", level: false, sound: { fade: false, cut: false, secs: 6, eq: false, preset: "Normal", bands: [0, 0, 0, 0, 0], mine: null } });
export async function setPrefs(next: Partial<Prefs>) {
  const p = { ...prefs.get(), ...next };
  prefs.set(p);
  await attempt(invoke("set_prefs", { prefs: p }));
  lyricsVersion.set(lyricsVersion.get() + 1);
}
let normalPlace: Place = localStorage.getItem("lyrics") === "side" ? "side" : "center";
export function showLyrics(at: Place | null) {
  if ((at === "full") !== (lyricsAt.get() === "full")) void invoke("fullscreen", { on: at === "full" });
  if (at === "center" || at === "side") localStorage.setItem("lyrics", (normalPlace = at));
  lyricsAt.set(at);
}
/** mini player aberto: o app fica guardado, do tamanho que estava */
export const mini = value<{ width: number; height: number; pin: boolean } | null>(null);
let changing = false; // a janela ainda está mudando de tamanho
export async function showMini(on: boolean) {
  if (changing || on === !!mini.get() || (on && (editing.get() || document.querySelector("dialog[open]")))) return;
  changing = true;
  try {
    if (on) {
      if (lyricsAt.get() === "full") showLyrics(lastPlace());
      menu.set(null);
      mini.set({ width: innerWidth, height: innerHeight, pin: true });
      const pin = await invoke<boolean>("mini", { on });
      mini.set({ ...mini.get()!, pin });
    } else {
      await invoke("mini", { on });
      mini.set(null);
    }
  } catch (e) {
    mini.set(null);
    notify(capital(e));
  }
  changing = false;
}
/** O botão da letra abre no último lugar usado; sair da tela cheia volta para ele. */
export const lastPlace = () => normalPlace;

/** arrastando músicas: quantas/qual e a playlist da barra lateral debaixo do mouse */
export const drag = value<{ label: string; over: string | null } | null>(null);

let received = performance.now(); // quando o último estado chegou
export function position() {
  const s = state.get();
  const p = s.playing ? s.pos + (performance.now() - received) / 1000 : s.pos;
  return s.duration > 0 ? Math.min(p, s.duration) : p;
}

export const send = (cmd: Command) => void invoke("player", { cmd }).catch((e) => notify(String(e)));

// Um relógio só para tudo que se mexe enquanto toca (tempo, progresso, equalizador): 4 vezes por
// segundo, no mesmo quadro. Animações CSS contínuas acordam a tela em todo quadro e gastam mais.
const ticks = new Set<() => void>();
let ticker = 0;
export function everyTick(f: () => void) {
  ticks.add(f);
  if (!ticker) ticker = window.setInterval(() => ticks.forEach((t) => t()), 250);
  return () => {
    ticks.delete(f);
    if (ticks.size) return;
    clearInterval(ticker);
    ticker = 0;
  };
}

let toastTimer = 0;
export function notify(text: string, undo: Undo = false) {
  toast.set({ text, undo });
  clearTimeout(toastTimer);
  toastTimer = window.setTimeout(() => toast.set({ text: "" }), undo ? 8000 : 5000);
}

// ---------------------------------------------------------------- mudanças nas listas
export const FAVORITES = "favoritas";
type Edit =
  | { op: "create"; name: string; tracks: string[] }
  | { op: "rename"; list: string; name: string }
  | { op: "delete"; list: string }
  | { op: "add" | "remove"; list: string; tracks: string[] }
  | { op: "move"; list: string; tracks: string[]; before: string | null }
  | { op: "order"; list: string; base: string[]; tracks: string[] };

/** Grava no banco. As listas novas chegam pelo evento "playlists". */
const save = (edit: Edit) => invoke<{ list: string; count: number }>("edit", { edit });
export const capital = (e: unknown) => String(e).replace(/^./, (c) => c.toUpperCase()) + ".";
export async function attempt<T>(p: Promise<T>) {
  try {
    return await p;
  } catch (e) {
    notify(capital(e));
  }
}
const listName = (id: string) => {
  const p = library.get().playlists.find((p) => p.id === id);
  return !p || p.favorites ? "Favoritas" : p.name;
};

export async function addTo(list: string, tracks: string[]) {
  const r = await attempt(save({ op: "add", list, tracks }));
  if (!r) return;
  if (!r.count) return notify(tracks.length === 1 ? `Já está em “${listName(list)}”.` : `Todas já estão em “${listName(list)}”.`);
  const rest = tracks.length - r.count;
  notify(`${plural(r.count)} em “${listName(list)}”${rest ? ` (${rest} já ${rest === 1 ? "estava" : "estavam"})` : ""}.`, true);
}
export async function removeFrom(list: string, tracks: string[]) {
  const r = await attempt(save({ op: "remove", list, tracks }));
  if (r?.count) notify(`${plural(r.count)} fora de “${listName(list)}”.`, true);
}
export const favorite = (tracks: string[], on: boolean) =>
  void attempt(save({ op: on ? "add" : "remove", list: FAVORITES, tracks }));
export const moveIn = (list: string, tracks: string[], before: string | null) =>
  attempt(save({ op: "move", list, tracks, before }));
export const reorder = (list: string, base: string[], tracks: string[]) =>
  attempt(save({ op: "order", list, base, tracks }));
/** A playlist na ordem do celular, se for diferente da daqui. As que só estão no PC ficam no fim. */
export function phoneOrder(p: Playlist) {
  const theirs = linkInfo.get()?.orders[p.id];
  if (!theirs) return null;
  const [here, there] = [new Set(p.tracks), new Set(theirs)];
  const shared = theirs.filter((id) => here.has(id));
  if (p.tracks.filter((id) => there.has(id)).every((id, i) => id === shared[i])) return null;
  return [...shared, ...p.tracks.filter((id) => !there.has(id))];
}
export async function usePhoneOrder(p: Playlist, tracks: string[]) {
  if (await attempt(reorder(p.id, p.tracks, tracks).then(() => true))) notify(`“${listName(p.id)}” ficou na ordem do celular.`, true);
}
export async function deleteList(list: string) {
  const name = listName(list);
  if (await attempt(save({ op: "delete", list }))) notify(`Playlist “${name}” excluída. Os arquivos continuam no PC.`, true);
}
export function askNewList(tracks: string[] = [], then?: (id: string) => void, name = "") {
  ask.set({
    title: "Nova playlist", label: "Nome", value: name, action: "Criar",
    done: async (name) => {
      try {
        const r = await save({ op: "create", name, tracks });
        if (tracks.length) notify(`${plural(r.count)} em “${name}”.`, true);
        then?.(r.list);
      } catch (e) {
        return String(e);
      }
    },
  });
}
/** Cria e abre uma playlist já com o nome. */
export async function createList(name: string, tracks: string[], then: (id: string) => void) {
  const r = await attempt(save({ op: "create", name, tracks }));
  if (!r) return;
  notify(`${plural(r.count)} em “${name}”.`, true);
  then(r.list);
}
export const askRename = (list: string) =>
  ask.set({
    title: "Renomear playlist", label: "Nome", value: listName(list), action: "Salvar",
    done: (name) => save({ op: "rename", list, name }).then(() => undefined, String),
  });
export async function undo() {
  const what = await attempt(invoke<string | null>("undo"));
  if (what !== undefined) notify(what ? `Desfeito: ${what[0].toLowerCase()}${what.slice(1)}.` : "Nada para desfazer.");
}
export type NewName = { id: string; artist: string; title: string };
/** Renomeia os arquivos. Devolve o motivo se nenhum mudou. */
export async function renameSongs(names: NewName[]): Promise<string | undefined> {
  try {
    const { count, failed } = await invoke<{ count: number; failed: string[] }>("rename_songs", { names });
    if (!count && failed.length) return capital(failed[0]);
    if (!count) return;
    const rest = failed.length ? ` ${failed.length === 1 ? "Um não mudou" : `${failed.length} não mudaram`}. ${failed[0]}.` : "";
    notify(`${count} ${count === 1 ? "nome corrigido" : "nomes corrigidos"}.${rest}`, true);
  } catch (e) {
    return capital(e);
  }
}
/** "Apagar dos dois lados". Devolve o motivo se nenhuma saiu. */
export async function erase(ids: string[]): Promise<string | undefined> {
  try {
    const { count, failed } = await invoke<{ count: number; failed: string[] }>("erase", { ids });
    if (!count) return failed[0];
    const rest = failed.length ? ` ${failed.length === 1 ? "Uma ficou" : `${failed.length} ficaram`}. ${failed[0]}.` : "";
    notify(`${plural(count)} ${count === 1 ? "apagada" : "apagadas"} do PC. No celular, ${count === 1 ? "some" : "somem"} ao sincronizar.${rest}`);
  } catch (e) {
    return String(e);
  }
}
export async function addFiles(list: string) {
  const n = await attempt(invoke<number | null>("add_files", { list }));
  if (typeof n === "number") notify(n ? `${plural(n)} em “${listName(list)}”.` : "Essas músicas já estavam na playlist.", n > 0);
}
export async function rescan() {
  if ((await attempt(invoke("rescan").then(() => true))) === true) notify("Biblioteca atualizada.");
}

export async function start() {
  await Promise.all([
    listen<PlayerState>("state", (e) => {
      received = performance.now();
      state.set(e.payload);
    }),
    listen<{ items: QueueItem[]; total: number }>("queue", (e) => queue.set(e.payload)),
    listen<Snapshot>("library", (e) => {
      open(e.payload);
      lyricsVersion.set(lyricsVersion.get() + 1); // arquivos podem ter mudado de nome
    }),
    listen<Playlist[]>("playlists", (e) => library.set({ ...library.get(), playlists: e.payload })),
    listen<string>("lyrics", () => lyricsVersion.set(lyricsVersion.get() + 1)),
    listen("album-search", () => void readSearch()),
    listen("albums", () => albumsAgain.set(albumsAgain.get() + 1)),
    listen<string>("error", (e) => notify(e.payload)),
    listen<[string, number, boolean][]>("info", (e) => {
      const lib = library.get();
      const tracks = new Map(lib.tracks);
      for (const [id, duration, cover] of e.payload) {
        const t = tracks.get(id);
        if (t) tracks.set(id, { ...t, duration, cover: cover || !!t.art, art: cover ? null : t.art });
      }
      library.set({ ...lib, tracks });
    }),
  ]);
  const s = await invoke<Snapshot>("load");
  document.title = s.name;
  open(s);
  prefs.set(await invoke<Prefs>("prefs"));
  const why = await invoke<string | null>("read_only");
  if (why) notify(capital(why));
}
type Snapshot = { name: string; folder: string; tracks: Track[]; order: string[]; playlists: Playlist[] };
const open = (s: Snapshot) =>
  library.set({ ...s, ready: true, tracks: new Map(s.tracks.map((t) => [t.id, { ...t, cover: t.cover || !!t.art, art: t.cover ? null : t.art }])) });

export const fmt = (sec: number) => {
  const s = Math.max(0, Math.floor(sec));
  const h = Math.floor(s / 3600);
  const mm = Math.floor((s % 3600) / 60);
  const ss = String(s % 60).padStart(2, "0");
  return h ? `${h}:${String(mm).padStart(2, "0")}:${ss}` : `${mm}:${ss}`;
};
export const plural = (n: number) => `${n.toLocaleString("pt-BR")} ${n === 1 ? "música" : "músicas"}`;
export const plain = (s: string) => s.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();
