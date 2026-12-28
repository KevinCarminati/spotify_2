// Álbuns: os definidos à mão e os que já estão escritos nos arquivos. Quem junta tudo é o Rust (albums.rs).
import { useVirtualizer } from "@tanstack/react-virtual";
import { invoke } from "@tauri-apps/api/core";
import { ArrowLeft, Pencil, Search, X } from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";
import { Art, type Pic } from "./Art";
import { artistsOf, everySong } from "./Artists";
import {
  albums, albumsAgain, attempt, capital, closeOver, defining, fmt, library, menu, notify, over, plain, plural, send, showOver, state, useValue, type Album, type Track,
} from "./store";
import { songMenu } from "./songMenu";

const ROW = 56;
const FEW = 5; // quantos aparecem no artista e na busca antes de "Ver todos"

export function useAlbums() {
  const lib = useValue(library);
  const again = useValue(albumsAgain);
  useEffect(() => {
    if (!lib.ready) return;
    let live = true;
    invoke<Album[]>("albums").then((a) => live && albums.set(a), () => {});
    return () => void (live = false);
  }, [lib.tracks, lib.order, lib.playlists, again]);
}

/** A capa do álbum: a guardada pelo app, a de uma das músicas ou o desenho. */
export function albumPic(a: Album, tracks: Map<string, Track>): Pic {
  if (a.art) return { id: a.id, cover: true, art: a.art };
  return a.songs.map((s) => tracks.get(s.id)).find((t) => t?.cover) ?? { id: a.name, cover: false, art: null };
}

/** `note`: no lugar do artista */
export function AlbumGrid({ items, note }: { items: Album[]; note?: (a: Album) => string }) {
  const tracks = useValue(library).tracks;
  const s = useValue(state);
  return (
    <div className="album-grid">
      {items.map((a) => (
        <button key={a.id} className="album-card" data-playing={s.playing && s.view === `album:${a.id}` ? "" : undefined} onClick={() => showOver({ album: a.id })}>
          <Art track={albumPic(a, tracks)} big />
          <strong title={a.name}>{a.name}</strong>
          <span className="by"><span>{note?.(a) ?? a.artist}</span>{a.year && <span>· {a.year}</span>}</span>
        </button>
      ))}
    </div>
  );
}

/** Alguns álbuns, com "Ver todos" se houver mais. */
export function SomeAlbums({ items, note }: { items: Album[]; note?: (a: Album) => string }) {
  const [all, setAll] = useState(false);
  if (!items.length) return null;
  return (
    <>
      <AlbumGrid items={all ? items : items.slice(0, FEW)} note={note} />
      {items.length > FEW && <button className="more" onClick={() => setAll(!all)}>{all ? "Mostrar menos" : `Ver todos (${items.length})`}</button>}
    </>
  );
}

type By = "most" | "name" | "year" | "artist";
const cmp = new Intl.Collator("pt-BR", { numeric: true, sensitivity: "base" }).compare;
const SORTS: Record<By, [string, (a: Album, b: Album) => number]> = {
  most: ["Mais músicas", (a, b) => b.songs.length - a.songs.length],
  name: ["Nome", (a, b) => cmp(a.name, b.name)],
  year: ["Ano", (a, b) => (b.year ?? 0) - (a.year ?? 0)],
  artist: ["Artista", (a, b) => cmp(a.artist, b.artist)],
};

/** Músicas que não estão em nenhum álbum. */
export function useLoose() {
  const lib = useValue(library);
  const list = useValue(albums);
  return useMemo(() => {
    const inside = new Set(list?.flatMap((a) => a.songs.map((s) => s.id)));
    return everySong(lib).filter((t) => !inside.has(t.id));
  }, [lib, list]);
}

export function Albums({ covered }: { covered: boolean }) {
  const list = useValue(albums);
  const loose = useLoose();
  const [by, setBy] = useState<By>(() => {
    const saved = localStorage.getItem("albums") as By;
    return saved in SORTS ? saved : "most";
  });
  const sorted = useMemo(() => [...(list ?? [])].sort(SORTS[by][1]), [list, by]);
  const big = sorted.filter((a) => a.songs.length > 1);
  const one = sorted.filter((a) => a.songs.length === 1);
  const count = sorted.reduce((n, a) => n + a.songs.length, 0);
  return (
    <main className="panel albums" inert={covered}>
      {list && (!list.length ? <>
        <h1>Álbuns</h1>
        <div className="none">
          <h2>Nenhum álbum ainda</h2>
          {loose.length > 0 ? <>
            <p>As suas músicas não têm o nome do álbum gravado no arquivo.</p>
            <p>Você pode definir os álbuns à mão. Fica tudo guardado no Gambify, e os arquivos não mudam.</p>
            <button className="solid" onClick={() => showOver({ loose: true })}>Definir à mão</button>
          </> : <p>Os álbuns aparecem aqui quando houver músicas na biblioteca.</p>}
        </div>
      </> : <>
        <header>
          <div><h1>Álbuns</h1><p>{list.length === 1 ? "1 álbum" : `${list.length.toLocaleString("pt-BR")} álbuns`} · {plural(count)}</p></div>
          <div className="choice" role="group" aria-label="Ordenar">
            {(Object.keys(SORTS) as By[]).map((k) => (
              <button key={k} aria-pressed={k === by} onClick={() => (localStorage.setItem("albums", k), setBy(k))}>{SORTS[k][0]}</button>
            ))}
          </div>
        </header>
        <AlbumGrid items={big} />
        {one.length > 0 && <><h2>Com uma música só</h2><AlbumGrid items={one} /></>}
        {loose.length > 0 && (
          <div className="loose-note">
            <div><strong>{plural(loose.length)} sem álbum</strong><p>Defina à mão as que você quiser.</p></div>
            <button className="soft" onClick={() => showOver({ loose: true })}>Ver e definir</button>
          </div>
        )}
      </>)}
    </main>
  );
}

/** "Sem álbum": marcar várias e definir de uma vez. */
export function Loose({ covered }: { covered: boolean }) {
  const all = useLoose();
  const s = useValue(state);
  const [query, setQuery] = useState("");
  const [sel, setSel] = useState<Set<string>>(new Set());
  const last = useRef("");
  const scroller = useRef<HTMLDivElement>(null);
  const rows = useMemo(() => {
    const words = plain(query).split(/\s+/).filter(Boolean);
    return all.filter((t) => words.every((w) => plain(`${t.artist} ${t.title}`).includes(w)));
  }, [all, query]);
  const picked = all.filter((t) => sel.has(t.id));
  const virtual = useVirtualizer({ count: rows.length, getScrollElement: () => scroller.current, estimateSize: () => ROW, getItemKey: (i) => rows[i].id, overscan: 6 });
  const mark = (t: Track, range: boolean) => {
    const next = new Set(sel);
    const on = !sel.has(t.id);
    const from = rows.findIndex((r) => r.id === last.current);
    const to = rows.indexOf(t);
    const some = range && from >= 0 ? rows.slice(Math.min(from, to), Math.max(from, to) + 1) : [t];
    for (const r of some) on ? next.add(r.id) : next.delete(r.id);
    last.current = t.id;
    setSel(next);
  };
  const play = (t: Track) => {
    if (t.missing) return notify("O arquivo desta música não foi encontrado.");
    const ids = rows.filter((r) => !r.missing).map((r) => r.id);
    send({ cmd: "play", ids, start: ids.indexOf(t.id), view: "sem-album" });
  };
  return (
    <main className="panel loose" inert={covered}>
      <header>
        <button className="icon" title="Voltar" onClick={closeOver}><ArrowLeft size={22} /></button>
        <div><h1>Sem álbum</h1><p>{plural(all.length)}. Marque as que são do mesmo álbum e defina de uma vez.</p></div>
        <label className="search">
          <Search size={16} />
          <input value={query} placeholder="Buscar nesta lista" spellCheck={false} onChange={(e) => (setQuery(e.target.value), scroller.current?.scrollTo(0, 0))}
            onKeyDown={(e) => e.key === "Escape" && setQuery("")} />
          {query && <button title="Limpar" onClick={() => setQuery("")}><X size={15} /></button>}
        </label>
      </header>
      <div className="loose-list" ref={scroller}>
        <div className="rows" style={{ height: rows.length * ROW }}>
          {virtual.getVirtualItems().map((v) => {
            const t = rows[v.index];
            return (
              <label key={t.id} className="row pick" data-current={t.id === s.id || undefined} data-missing={t.missing || undefined} style={{ transform: `translateY(${v.start}px)` }}
                onDoubleClick={() => play(t)}
                onContextMenu={(e) => menu.set({ x: e.clientX, y: e.clientY, items: songMenu(sel.has(t.id) ? picked : [t], () => play(t)) })}>
                <input type="checkbox" checked={sel.has(t.id)} aria-label={`Marcar “${t.title}”`} onClick={(e) => mark(t, e.shiftKey)} onChange={() => {}} />
                <Art track={t} />
                <span className="names"><strong>{t.title}</strong><span>{t.artist}</span></span>
                <span className="dur">{t.duration > 0 ? fmt(t.duration) : ""}</span>
              </label>
            );
          })}
        </div>
        {!rows.length && <p className="empty">{query ? `Nada encontrado para “${query}”.` : "Todas as músicas já têm álbum."}</p>}
      </div>
      <footer>
        <p role="status">{picked.length ? `${plural(picked.length)} ${picked.length === 1 ? "marcada" : "marcadas"}` : "Nenhuma marcada"}</p>
        {picked.length > 0 && <button className="text" onClick={() => setSel(new Set())}>Desmarcar</button>}
        <button className="solid" disabled={!picked.length} onClick={() => defining.set({ tracks: picked })}><Pencil size={16} /> Definir álbum</button>
      </footer>
    </main>
  );
}

const size = (n: number) => (n >= 1 << 20 ? `${(n / (1 << 20)).toFixed(1).replace(".", ",")} MB` : `${Math.max(1, Math.round(n / 1024))} KB`);
type Accepted = { art: string; from: [number, number, number]; to: [number, number, number] };

/** Janela "Definir álbum" (músicas escolhidas) ou "Corrigir álbum". */
export function EditAlbum({ at, onClose }: { at: { tracks: Track[] } | { album: Album }; onClose: () => void }) {
  const ref = useRef<HTMLDialogElement>(null);
  const tracks = useValue(library).tracks;
  const old = "album" in at ? at.album : null;
  const songs = old?.songs ?? ("tracks" in at ? at.tracks.map((t) => ({ id: t.id, n: null })) : []);
  const [name, setName] = useState(old?.name ?? "");
  const [artist, setArtist] = useState(() => old?.artist ?? ("tracks" in at ? artistsFirst(at.tracks) : ""));
  const [year, setYear] = useState(old?.year ? String(old.year) : "");
  /** undefined: como estava; null: tirar */
  const [art, setArt] = useState<string | null | undefined>(undefined);
  const [note, setNote] = useState("");
  const [error, setError] = useState("");
  const busy = useRef(false);
  useEffect(() => {
    ref.current!.showModal();
    ref.current!.querySelector<HTMLInputElement>("#album-name")!.select();
  }, []);
  const shown: Pic = art ? { id: art, cover: true, art } : old && art === undefined ? albumPic(old, tracks) : { id: name || "álbum", cover: false, art: null };

  const close = () => {
    if (art) void invoke("album_art_drop"); // escolheu uma capa e desistiu
    onClose();
  };
  const pick = async () => {
    try {
      const a = await invoke<Accepted | null>("album_art_pick");
      if (!a) return;
      setArt(a.art);
      setNote(`De ${a.from[0]}×${a.from[1]} e ${size(a.from[2])} para ${a.to[0]}×${a.to[1]} e ${size(a.to[2])}. A sua imagem continua onde está.`);
      setError("");
    } catch (e) {
      setError(capital(e));
    }
  };
  const submit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (busy.current) return;
    if (year.trim() && !/^\d{4}$/.test(year.trim())) return setError("O ano precisa ter quatro números.");
    busy.current = true;
    try {
      const id = await invoke<string>("album_set", { edit: {
        id: old && !old.id.startsWith("file:") ? old.id : null, songs, name, artist, year: year.trim() ? Number(year) : null,
        art: art ? { use: art } : art === null ? "remove" : "keep",
      } });
      albums.set(await invoke<Album[]>("albums"));
      // o álbum corrigido pode ter mudado de ID; o novo abre no lugar da lista
      const rest = over.get().filter((o) => !("album" in o && (o.album === old?.id || o.album === id)));
      over.set([...rest, { album: id }]);
      notify(`${plural(songs.length)} em “${name.trim()}”.`);
      onClose();
    } catch (e) {
      setError(capital(e));
    } finally {
      busy.current = false;
    }
  };
  return (
    <dialog ref={ref} className="edit-name" aria-label={old ? "Corrigir álbum" : "Definir álbum"} onCancel={(e) => (e.preventDefault(), close())} onKeyDown={(e) => e.stopPropagation()}
      onPointerDown={(e) => e.target === ref.current && close()}>
      <form onSubmit={submit} noValidate>
        <h2>{old ? "Corrigir álbum" : "Definir álbum"}</h2>
        <p className="ask-text">Vale para {plural(songs.length)}. Fica guardado no Gambify, e os arquivos não mudam.</p>
        <label htmlFor="album-name">Álbum</label>
        <input id="album-name" value={name} maxLength={200} autoComplete="off" spellCheck={false} aria-describedby="album-error" onChange={(e) => (setName(e.target.value), setError(""))} />
        <label htmlFor="album-artist">Artista do álbum</label>
        <input id="album-artist" value={artist} maxLength={200} autoComplete="off" spellCheck={false} onChange={(e) => (setArtist(e.target.value), setError(""))} />
        <label htmlFor="album-year">Ano (opcional)</label>
        <input id="album-year" value={year} maxLength={4} inputMode="numeric" autoComplete="off" onChange={(e) => (setYear(e.target.value), setError(""))} />
        <div className="album-art">
          <Art track={shown} big />
          <div>
            <button type="button" className="soft" onClick={() => void pick()}>Escolher capa…</button>
            {(art || (art === undefined && old?.art)) && <button type="button" className="text" onClick={() => (setArt(null), setNote(""))}>Tirar</button>}
            <p role="status">{note || "JPEG ou PNG. É conferida e reduzida antes de guardar."}</p>
          </div>
        </div>
        <p id="album-error" className="error" aria-live="polite">{error}</p>
        <div className="actions">
          <button type="button" className="text" onClick={close}>Cancelar</button>
          <button className="solid">Salvar</button>
        </div>
      </form>
    </dialog>
  );
}
const artistsFirst = (tracks: Track[]) => artistsOf(tracks[0]?.artist ?? "")[0]?.name ?? "";

export async function removeFromAlbum(tracks: Track[]) {
  if ((await attempt(invoke("album_remove", { tracks: tracks.map((t) => t.id) }).then(() => true))) !== true) return;
  albums.set(await invoke<Album[]>("albums"));
  notify(tracks.length === 1 ? `“${tracks[0].title}” saiu do álbum.` : `${plural(tracks.length)} fora do álbum.`);
}
