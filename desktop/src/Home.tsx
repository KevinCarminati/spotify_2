import { invoke } from "@tauri-apps/api/core";
import { Flame, FolderPlus, Heart, History, Library, Pause, Play, Sparkles } from "lucide-react";
import { useEffect, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { albumPic } from "./Albums";
import { Art } from "./Art";
import { ArtistLinks, artistsOf, everySong } from "./Artists";
import { autoOf, autos } from "./autos";
import { month, MONTHS, startOf, time, type Span } from "./month";
import { songMenu } from "./songMenu";
import { fresh } from "./year";
import { YearBanner } from "./Retro";
import {
  albums, attempt, FAVORITES, library, menu, notify, send, showArtist, showOver, state, usePart, useValue, value, type Album, type Track,
} from "./store";

const PLACES = 6; // atalhos no topo
const TOP = 6;
const SHELF = 20; // o máximo numa fileira; aparecem só as que cabem
const ENOUGH = 4; // com menos músicas que isto, a parte não aparece

// ---------------------------------------------------------------- de onde se tocou por último
const KEY = "ultimas";
const places = value<string[]>((() => {
  try {
    return (JSON.parse(localStorage.getItem(KEY) ?? "[]") as unknown[]).filter((x) => typeof x === "string") as string[];
  } catch {
    return [];
  }
})());

/** Lembra as listas, os álbuns e os artistas tocados por último. */
export function usePlaces() {
  const view = usePart(state, (s) => (s.playing ? s.view : ""));
  useEffect(() => {
    const now = places.get();
    if (!view || view === now[0]) return;
    const next = [view, ...now.filter((v) => v !== view)].slice(0, 20);
    places.set(next);
    localStorage.setItem(KEY, JSON.stringify(next));
  }, [view]);
}

type Place = { view: string; name: string; art: ReactNode; ids: string[]; open: () => void };
const tile = (look: string, icon: ReactNode) => <span className={`tile ${look}`}>{icon}</span>;
const AUTO = { top: Flame, new: Sparkles, old: History };

/** O que uma lista, um álbum ou um artista mostra no atalho. null: não existe mais, ou está sem músicas. */
function place(view: string, lib: ReturnType<typeof library.get>, songs: Track[], records: Album[] | null, lists: ReturnType<typeof autos.get>, onView: (id: string) => void): Place | null {
  const make = (name: string, art: ReactNode, ids: string[], open = () => onView(view)) => {
    const ok = ids.filter((id) => lib.tracks.get(id)?.missing === false);
    return ok.length ? { view, name, art, ids: ok, open } : null;
  };
  if (view === "biblioteca") return make("Todas as músicas", tile("accent", <Library size={24} />), lib.order);
  const auto = autoOf(view);
  if (auto) {
    const Icon = AUTO[auto.kind];
    return make(auto.name, tile(`auto-${auto.kind}`, <Icon size={24} />), lists?.[auto.kind].ids ?? []);
  }
  if (view.startsWith("album:")) {
    const a = records?.find((a) => `album:${a.id}` === view);
    return a ? make(a.name, <Art track={albumPic(a, lib.tracks)} />, a.songs.map((s) => s.id), () => showOver({ album: a.id })) : null;
  }
  if (view.startsWith("artista:")) {
    const own = (t: Track) => artistsOf(t.artist).find((a) => `artista:${a.key}` === view);
    const mine = songs.filter(own);
    const name = mine.length ? own(mine[0])!.name : "";
    return make(name, <Art track={mine.find((t) => t.cover) ?? mine[0]} />, mine.map((t) => t.id), () => showArtist(name));
  }
  const p = lib.playlists.find((p) => p.id === view);
  if (!p) return null;
  return make(p.favorites ? "Favoritas" : p.name, p.favorites ? tile("red", <Heart size={24} fill="currentColor" />)
    : <Art track={p.tracks.map((id) => lib.tracks.get(id)).find((t) => t?.cover) ?? lib.tracks.get(p.tracks[0])} />, p.tracks);
}

// ---------------------------------------------------------------- músicas
/** Toca a música e segue pela lista em que ela está. Se já for a atual, pausa ou continua. */
function toggle(t: Track, ids: string[], view: string) {
  if (state.get().id === t.id) return send({ cmd: "toggle" });
  if (t.missing) return notify("O arquivo desta música não foi encontrado.");
  const ok = ids.filter((id) => library.get().tracks.get(id)?.missing === false);
  send({ cmd: "play", ids: ok, start: Math.max(0, ok.indexOf(t.id)), view });
}
type Songs = { ids: string[]; view: string; notes?: Map<string, string> };
const options = (t: Track, { ids, view }: Songs) => (e: React.MouseEvent) =>
  menu.set({ x: e.clientX, y: e.clientY, items: songMenu([t], () => toggle(t, ids, view)) });

function Go({ on, name, onClick }: { on: boolean; name: string; onClick: () => void }) {
  return (
    <button className="go" title={on ? "Pausar" : `Tocar ${name}`} onClick={onClick}>
      {on ? <Pause size={17} fill="currentColor" /> : <Play size={17} fill="currentColor" className="nudge" />}
    </button>
  );
}

/** Uma fileira de capas, com as que couberem na largura. */
function Shelf(songs: Songs) {
  const { tracks } = useValue(library);
  const s = { id: usePart(state, (s) => s.id), playing: usePart(state, (s) => s.playing) };
  const box = useRef<HTMLDivElement>(null);
  const [fit, setFit] = useState(0);
  useLayoutEffect(() => {
    // os mesmos números do CSS: colunas de 124, com 16 entre elas
    const measure = () => setFit(Math.max(1, Math.floor((box.current!.clientWidth + 16) / 140)));
    measure();
    const ob = new ResizeObserver(measure);
    ob.observe(box.current!);
    return () => ob.disconnect();
  }, []);
  return (
    <div className="shelf" ref={box}>
      {songs.ids.slice(0, Math.min(fit, SHELF)).map((id) => {
        const t = tracks.get(id);
        const on = id === s.id && s.playing;
        return t && (
          <div key={id} className="song-card" data-current={id === s.id || undefined} data-on={on || undefined} onContextMenu={options(t, songs)}>
            <div className="pic">
              <button className="open" tabIndex={-1} aria-hidden onClick={() => toggle(t, songs.ids, songs.view)}><Art track={t} big /></button>
              <Go on={on} name={t.title} onClick={() => toggle(t, songs.ids, songs.view)} />
            </div>
            <strong title={t.title}>{t.title}</strong>
            <span>{songs.notes?.get(id) ?? <ArtistLinks text={t.artist} />}</span>
          </div>
        );
      })}
    </div>
  );
}

function Ranks(songs: Songs) {
  const { tracks } = useValue(library);
  const now = usePart(state, (s) => s.id);
  return (
    <div className="ranks">
      {songs.ids.slice(0, TOP).map((id, i) => {
        const t = tracks.get(id);
        return t && (
          <button key={id} className="rank" title="Tocar" data-current={id === now || undefined} onClick={() => toggle(t, songs.ids, songs.view)} onContextMenu={options(t, songs)}>
            <b>{i + 1}</b><Art track={t} />
            <span className="names"><strong>{t.title}</strong><span>{t.artist}</span></span>
            <small>{songs.notes?.get(id)}</small>
          </button>
        );
      })}
    </div>
  );
}

function Part({ title, note, all, children }: { title: string; note?: string; all?: () => void; children: ReactNode }) {
  return (
    <section aria-label={title}>
      <header><h2>{title}</h2>{note && <small>{note}</small>}{all && <button onClick={all}>Ver todas</button>}</header>
      {children}
    </section>
  );
}

/** O mês até agora; abre "Seu som". */
function Month({ onSound }: { onSound: () => void }) {
  const { tracks } = useValue(library);
  const heard = useValue(autos); // muda depois que cada música entra no histórico
  const [got, setGot] = useState<{ y: number; m: number; span: Span } | null>(null);
  useEffect(() => {
    if (!heard) return;
    let live = true;
    const d = new Date();
    const [y, m] = [d.getFullYear(), d.getMonth()];
    const from = startOf(y, m);
    invoke<Span>("heard", { before: from, from, to: startOf(y, m + 1) }).then((span) => live && setGot({ y, m, span }), () => {});
    return () => void (live = false);
  }, [heard]);
  const s = useMemo(() => got && month(got.span, got.y, got.m, tracks), [got, tracks]);
  if (!s?.songs.length) return null;
  const count = s.songs.reduce((n, x) => n + x.count, 0);
  const max = Math.max(...s.days);
  return (
    <button className="month" title="Abrir Seu som" onClick={onSound}>
      <div>
        <strong>{time(s.total)} em {MONTHS[got!.m]}</strong>
        <span>{count.toLocaleString("pt-BR")} {count === 1 ? "música tocada" : "músicas tocadas"}.{s.artists[0] && ` Quem mais tocou: ${s.artists[0].name}`}</span>
      </div>
      <div className="days" aria-hidden>{s.days.map((v, i) => <i key={i} data-off={!v || undefined} style={{ height: v ? 8 + (36 * v) / max : 5 }} />)}</div>
    </button>
  );
}

function hello() {
  const h = new Date().getHours();
  return h < 5 || h >= 18 ? "Boa noite" : h < 12 ? "Bom dia" : "Boa tarde";
}

export function Home({ covered, onView, onSound }: { covered: boolean; onView: (id: string) => void; onSound: () => void }) {
  const lib = useValue(library);
  const records = useValue(albums);
  const lists = useValue(autos);
  const last = useValue(places);
  const s = { view: usePart(state, (s) => s.view), playing: usePart(state, (s) => s.playing) };
  const [picking, setPicking] = useState(false);
  const [stuck, setStuck] = useState(false); // como nas listas, a cor do topo some ao rolar
  const songs = useMemo(() => everySong(lib), [lib]);
  const again = useMemo(() => {
    const out: Place[] = [];
    // sem ter tocado o bastante, completa com as listas de sempre
    for (const v of new Set([...last, "biblioteca", FAVORITES, ...lib.playlists.map((p) => p.id)])) {
      const p = out.length < PLACES && place(v, lib, songs, records, lists, onView);
      if (p) out.push(p);
    }
    return out;
  }, [last, lib, songs, records, lists]);

  let body: ReactNode = null;
  if (lib.ready && !songs.length) body = (
    <div className="start">
      <h2>Suas músicas aparecem aqui</h2>
      <p>Escolha a pasta onde elas estão. Os arquivos continuam no lugar.</p>
      <button className="solid" disabled={picking} onClick={() => {
        setPicking(true);
        void attempt(invoke<boolean>("folder_add").then((ok) => void (ok && notify("Pasta adicionada.")))).then(() => setPicking(false));
      }}><FolderPlus size={18} />Escolher pasta</button>
    </div>
  );
  else if (lib.ready) {
    const forgotten = !!lists && lists.old.ids.length >= ENOUGH;
    body = <>
      <h1>{hello()}</h1>
      {fresh() !== null && <YearBanner y={fresh()!} />}
      <div className="again">
        {again.map((p) => {
          const on = s.playing && s.view === p.view;
          return (
            <div key={p.view} data-on={on || undefined}>
              <button className="open" onClick={p.open}>{p.art}<strong title={p.name}>{p.name}</strong></button>
              <Go on={on} name={p.name} onClick={() => (s.view === p.view && state.get().id ? send({ cmd: "toggle" }) : send({ cmd: "play", ids: p.ids, start: 0, view: p.view }))} />
            </div>
          );
        })}
      </div>
      {lists && lists.recent.length > 0 && <Part title="Ouvidas recentemente"><Shelf ids={lists.recent} view="recentes" /></Part>}
      <Month onSound={onSound} />
      {lists && lists.top.ids.length >= ENOUGH && (
        <Part title="Mais ouvidas" note="últimos 30 dias" all={() => onView("auto:top")}><Ranks {...lists.top} view="auto:top" /></Part>
      )}
      {forgotten ? <Part title="Faz tempo que não toca" all={() => onView("auto:old")}><Shelf {...lists.old} view="auto:old" /></Part>
        : lists && lists.new.ids.length > 0 && <Part title="Ainda não tocadas" all={() => onView("auto:new")}><Shelf ids={lists.new.ids} view="auto:new" /></Part>}
      {lib.order.length > 0 && <Part title="Adicionadas por último" all={() => onView("biblioteca")}><Shelf ids={lib.order} view="biblioteca" /></Part>}
    </>;
  }
  return (
    <main className="panel main" data-stuck={stuck || undefined} inert={covered}>
      <div className="scroll home" onScroll={(e) => setStuck(e.currentTarget.scrollTop > 120)}>{body}</div>
    </main>
  );
}
