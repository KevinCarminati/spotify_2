import { useVirtualizer } from "@tanstack/react-virtual";
import { Heart, Search as Lens, X } from "lucide-react";
import { useDeferredValue, useEffect, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { SomeAlbums } from "./Albums";
import { Art } from "./Art";
import { ArtistLinks, artistsOf, everySong, Hit } from "./Artists";
import { songMenu } from "./songMenu";
import { albums, fmt, library, menu, notify, plain, plural, searching, send, showArtist, state, usePart, useValue, type Track } from "./store";

const ROW = 56;
const SONGS = 5; // quantas aparecem antes de "Ver todas"
const CARDS = 6;

/** Músicas numa área que rola. Só desenha as visíveis. */
function Songs({ tracks, words, scroller }: { tracks: Track[]; words: string[]; scroller: React.RefObject<HTMLElement | null> }) {
  const s = { id: usePart(state, (s) => s.id) };
  const box = useRef<HTMLDivElement>(null);
  const [top, setTop] = useState(0);
  useLayoutEffect(() => {
    const page = box.current!.closest("main")!; // `scroller` ainda não existe quando a tela abre já com resultados
    setTop(box.current!.getBoundingClientRect().top - page.getBoundingClientRect().top + page.scrollTop);
  }, []);
  const virtual = useVirtualizer({
    count: tracks.length, getScrollElement: () => scroller.current, estimateSize: () => ROW,
    getItemKey: (i) => tracks[i].id, overscan: 6, scrollMargin: top,
  });
  return (
    <div className="rows" ref={box} style={{ height: tracks.length * ROW }}>
      {virtual.getVirtualItems().map((v) => {
        const t = tracks[v.index];
        return (
          <div key={t.id} className="row hit" role="button" tabIndex={0} data-current={t.id === s.id || undefined} data-missing={t.missing || undefined}
            title={t.missing ? "Arquivo não encontrado" : undefined} style={{ transform: `translateY(${v.start - top}px)` }}
            onDoubleClick={() => playFrom(t)}
            onContextMenu={(e) => menu.set({ x: e.clientX, y: e.clientY, items: songMenu([t], () => playFrom(t)) })}
            onKeyDown={(e) => {
              const to = e.key === "ArrowDown" ? e.currentTarget.nextElementSibling : e.key === "ArrowUp" ? e.currentTarget.previousElementSibling : null;
              if (e.key === "Enter") playFrom(t);
              if (e.key.startsWith("Arrow") && !e.ctrlKey) e.preventDefault();
              (to as HTMLElement | null)?.focus();
            }}>
            <Art track={t} />
            <div className="names"><strong><Hit text={t.title} words={words} /></strong><span><ArtistLinks row text={t.artist} words={words} /></span></div>
            <span className="dur">{t.duration > 0 ? fmt(t.duration) : ""}</span>
          </div>
        );
      })}
    </div>
  );
}

/** Toca a música e segue por "Todas as músicas". */
function playFrom(t: Track | undefined) {
  if (!t) return;
  if (t.missing) return notify("O arquivo desta música não foi encontrado.");
  const lib = library.get();
  const inLibrary = lib.order.includes(t.id); // senão, só está em alguma playlist
  const ids = (inLibrary ? lib.order : everySong(lib).map((x) => x.id)).filter((id) => lib.tracks.get(id)?.missing === false);
  send({ cmd: "play", ids, start: Math.max(0, ids.indexOf(t.id)), view: inLibrary ? "biblioteca" : "busca" });
}

function Cards({ title, items }: { title: string; items: { key: string; art: ReactNode; name: ReactNode; count: number; open: () => void }[] }) {
  const [all, setAll] = useState(false);
  if (!items.length) return null;
  return (
    <section aria-label={title}>
      <h2>{title}</h2>
      <div className="cards">
        {(all ? items : items.slice(0, CARDS)).map((i) => (
          <button key={i.key} className="list" onClick={i.open}>
            {i.art}<span className="names"><strong>{i.name}</strong><span>{plural(i.count)}</span></span>
          </button>
        ))}
      </div>
      {items.length > CARDS && <button className="more" onClick={() => setAll(!all)}>{all ? "Mostrar menos" : `Ver todos (${items.length})`}</button>}
    </section>
  );
}

export function Search({ covered, onView }: { covered: boolean; onView: (id: string) => void }) {
  const lib = useValue(library);
  const { text, focus } = useValue(searching);
  const query = useDeferredValue(text);
  const records = useValue(albums);
  const [all, setAll] = useState(false);
  const input = useRef<HTMLInputElement>(null);
  const scroller = useRef<HTMLElement>(null);
  useEffect(() => {
    if (covered) return;
    input.current!.focus();
    input.current!.select();
  }, [focus]);
  useLayoutEffect(() => void scroller.current!.scrollTo(0, 0), [query]);

  // tudo o que aparece em alguma lista, com o texto da busca já pronto
  const songs = useMemo(() => {
    const inside = new Map(records?.flatMap((a) => a.songs.map((x) => [x.id, a.name] as const)));
    return everySong(lib).map((t) => ({ t, title: plain(t.title), hay: plain(`${t.title} ${t.artist} ${inside.get(t.id) ?? ""}`), artists: artistsOf(t.artist) }));
  }, [lib, records]);
  const words = useMemo(() => plain(query).split(/\s+/).filter(Boolean), [query]);
  const found = useMemo(() => {
    const has = (s: string) => words.every((w) => s.includes(w));
    if (!words.length) return null;
    const rank = (title: string) => (title.startsWith(words[0]) ? 0 : title.includes(words[0]) ? 1 : 2);
    const hits = songs.filter((s) => has(s.hay)).sort((a, b) => rank(a.title) - rank(b.title));
    const artists = new Map<string, { key: string; name: string; tracks: Track[] }>();
    for (const s of songs)
      for (const { key, name } of s.artists)
        if (has(key)) {
          const a = artists.get(key) ?? { key, name, tracks: [] };
          if (!a.tracks.includes(s.t)) a.tracks.push(s.t);
          artists.set(key, a);
        }
    return {
      tracks: hits.map((s) => s.t),
      artists: [...artists.values()].sort((a, b) => b.tracks.length - a.tracks.length),
      albums: (records ?? []).filter((a) => has(plain(a.name))),
      lists: lib.playlists.filter((p) => has(plain(p.favorites ? "Favoritas" : p.name))),
    };
  }, [songs, words, lib.playlists, records]);
  const change = (text: string) => (searching.set({ ...searching.get(), text }), setAll(false));

  return (
    <main className="panel search-page" ref={scroller} inert={covered}>
      <label className="search">
        <Lens size={18} />
        <input ref={input} value={text} placeholder="Músicas, artistas, álbuns e playlists" aria-label="Buscar em toda a biblioteca" spellCheck={false}
          onChange={(e) => change(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === "Escape") change("");
            if (e.key === "Enter") playFrom(found?.tracks.find((t) => !t.missing));
            if (e.key === "ArrowDown") {
              e.preventDefault();
              scroller.current!.querySelector<HTMLElement>(".row")?.focus();
            }
          }} />
        {text ? <button title="Limpar" onClick={() => change("")}><X size={17} /></button> : <kbd>Ctrl+K</kbd>}
      </label>
      {!found ? <p className="note wait">Procure em toda a biblioteca, sem precisar abrir a lista certa.</p>
        : !found.tracks.length && !found.artists.length && !found.lists.length && !found.albums.length ? <p className="note wait">Nada encontrado para “{query}”.</p> : <>
          {found.albums.length > 0 && <section aria-label="Álbuns"><h2>Álbuns</h2><SomeAlbums key={query} items={found.albums} /></section>}
          {found.tracks.length > 0 && (
            <section aria-label="Músicas">
              <h2>Músicas</h2>
              <Songs tracks={all ? found.tracks : found.tracks.slice(0, SONGS)} words={words} scroller={scroller} />
              {found.tracks.length > SONGS && (
                <button className="more" onClick={() => setAll(!all)}>{all ? "Mostrar menos" : `Ver todas (${found.tracks.length})`}</button>
              )}
            </section>
          )}
          <Cards title="Artistas" items={found.artists.map((a) => ({
            key: a.key, count: a.tracks.length, name: <Hit text={a.name} words={words} />,
            art: <span className="round"><Art track={a.tracks.find((t) => t.cover) ?? a.tracks[0]} /></span>,
            open: () => showArtist(a.name),
          }))} />
          <Cards title="Playlists" items={found.lists.map((p) => ({
            key: p.id, count: p.tracks.length, name: <Hit text={p.favorites ? "Favoritas" : p.name} words={words} />,
            art: p.favorites ? <span className="tile red"><Heart size={20} fill="currentColor" /></span>
              : <Art track={p.tracks.map((id) => lib.tracks.get(id)).find((t) => t?.cover) ?? lib.tracks.get(p.tracks[0])} />,
            open: () => onView(p.id),
          }))} />
        </>}
    </main>
  );
}
