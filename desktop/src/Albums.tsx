// Álbuns: os definidos à mão e os que já estão escritos nos arquivos. Quem junta tudo é o Rust (albums.rs).
import { useVirtualizer } from "@tanstack/react-virtual";
import { invoke } from "@tauri-apps/api/core";
import { ArrowLeft, Globe, Pencil, Search, X } from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";
import { Art, type Pic } from "./Art";
import { artistsOf, everySong } from "./Artists";
import {
  albums, albumSearch, albumsAgain, ask, attempt, capital, closeOver, defining, fmt, library, menu, notify, over, plain, plural, readSearch, send, showOver, state, usePart, useValue, type Album, type AlbumSearch, type Track,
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
    void readSearch();
    return () => void (live = false);
  }, [lib.order, lib.playlists, again]); // sem lib.tracks: a duração das músicas chega aos poucos
}

/** A capa do álbum: a guardada pelo app, a de uma das músicas ou o desenho. */
export function albumPic(a: Album, tracks: Map<string, Track>): Pic {
  if (a.art) return { id: a.id, cover: true, art: a.art };
  return a.songs.map((s) => tracks.get(s.id)).find((t) => t?.cover) ?? { id: a.name, cover: false, art: null };
}

/** `note`: no lugar do artista */
export function AlbumGrid({ items, note }: { items: Album[]; note?: (a: Album) => string }) {
  const tracks = useValue(library).tracks;
  const s = { playing: usePart(state, (s) => s.playing), view: usePart(state, (s) => s.view) };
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
            <p>O Gambify pode procurar pelo título e pelo artista, ou você define à mão. Nos dois casos, os arquivos não mudam.</p>
            <div><FindButton className="solid">Procurar na internet</FindButton><button className="soft" onClick={() => showOver({ loose: true })}><Pencil size={16} /> Definir à mão</button></div>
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
            <div><strong>{plural(loose.length)} sem álbum</strong><p>Procure na internet ou defina à mão.</p></div>
            <button className="soft" onClick={() => showOver({ loose: true })}>Ver e definir</button>
            <FindButton className="soft">Procurar</FindButton>
          </div>
        )}
      </>)}
    </main>
  );
}

/** Abre a tela da busca; o texto diz em que pé ela está. */
export function FindButton({ className, children }: { className: string; children: string }) {
  const s = useValue(albumSearch);
  return <button className={className} onClick={() => showOver({ find: true })}><Globe size={16} /> {!s?.total ? children : s.ended ? "Conferir os achados" : "Ver o andamento"}</button>;
}
/** Uma linha sobre a busca, para a barra lateral. */
export function searchNote(s: AlbumSearch | null) {
  return !s?.total ? "" : s.ended ? "Falta conferir" : `Procurando: ${s.done} de ${s.total}`;
}

/** Procurar os álbuns na internet: explicar, acompanhar e conferir. */
export function FindAlbums({ covered }: { covered: boolean }) {
  const s = useValue(albumSearch);
  const tracks = useValue(library).tracks;
  const [off, setOff] = useState<Set<string>>(new Set());
  const [picks, setPicks] = useState<Record<string, string>>({});
  const [busy, setBusy] = useState(false);
  useEffect(() => void readSearch(), []);
  const run = async (f: () => Promise<unknown>) => {
    if (busy) return;
    setBusy(true);
    await attempt(f());
    await readSearch();
    setBusy(false);
  };
  const names = (songs: { id: string }[]) => songs.map((x) => tracks.get(x.id)?.title).filter(Boolean).join(", ");
  const kept = s?.found.filter((f) => !off.has(f.group)) ?? [];
  const count = kept.reduce((n, f) => n + f.songs.length, 0) + Object.keys(picks).length;
  const save = () => run(async () => {
    const n = await invoke<number>("album_search_save", { keep: kept.map((f) => f.group), picks });
    albums.set(await invoke<Album[]>("albums"));
    closeOver();
    notify(`${plural(n)} ${n === 1 ? "ganhou" : "ganharam"} álbum.`);
  });
  const title = !s?.total ? "Procurar os álbuns" : s.ended ? "Confira os álbuns" : "Procurando os álbuns";
  return (
    <main className="panel find-albums" inert={covered}>
      <div className="find-body">
        <header><button className="icon" title="Voltar" onClick={closeOver}><ArrowLeft size={22} /></button><h1>{title}</h1></header>
        {!s ? null : !s.total ? (
          s.fresh + s.again === 0 ? <p>Não há músicas sem álbum para procurar.</p> : <>
            <p>{s.fresh ? <>O Gambify vai consultar o MusicBrainz para {plural(s.fresh)} sem álbum{s.again > 0 && `. Outras ${s.again} já foram procuradas, sem resultado`}.</>
              : <>{plural(s.again)} sem álbum já {s.again === 1 ? "foi procurada" : "foram procuradas"}, sem resultado. Dá para tentar de novo.</>} Só o título e o artista são enviados.</p>
            <p>O que você definiu à mão não muda, e nada é gravado nos arquivos das músicas.</p>
            <div className="find-actions"><button className="solid" disabled={busy} onClick={() => void run(() => invoke("album_search_start"))}><Globe size={16} /> Procurar</button><button className="soft" onClick={closeOver}>Agora não</button></div>
          </>
        ) : !s.ended ? <>
          <div className="find-bar" role="progressbar" aria-label="Andamento" aria-valuenow={s.done} aria-valuemax={s.total}><i style={{ width: `${(s.done / s.total) * 100}%` }} /></div>
          <p className="find-count">{s.done} de {plural(s.total)}</p>
          <p>Com muitas músicas, pode levar mais de meia hora. Dá para continuar usando o Gambify: a busca segue em segundo plano.</p>
          <div className="find-actions"><button className="soft" onClick={() => void invoke("album_search_stop")}>Parar</button></div>
          <p>Se você parar, o que já foi achado fica para conferir, e o resto continua na próxima busca.</p>
        </> : <>
          {s.error && <p className="find-error">{s.error} O que já foi achado está aqui, e o resto continua na próxima busca.</p>}
          {s.found.length + s.asks.length > 0 ? <p>Desmarque o que estiver errado, inclusive se a capa não for a certa. Nada é gravado nos arquivos das músicas.</p> : <p>Nenhum álbum foi achado desta vez.</p>}
          {s.found.length > 0 && <h2>Achados</h2>}
          {[...s.found].sort((a, b) => b.songs.length - a.songs.length).map((f) => (
            <label key={f.group} className="found-album">
              <input type="checkbox" checked={!off.has(f.group)} onChange={() => {
                const next = new Set(off);
                if (!next.delete(f.group)) next.add(f.group);
                setOff(next);
              }} />
              <Art track={{ id: f.name, cover: !!f.art, art: f.art }} big />
              <span className="names">
                <strong>{f.name}</strong>
                <span>{f.artist}{f.year && ` · ${f.year}`} · {plural(f.songs.length)}{f.single && " · single"}{!f.art && " · capa não encontrada"}</span>
                <span>{names(f.songs)}</span>
              </span>
            </label>
          ))}
          {s.asks.length > 0 && <h2>Mais de um resultado</h2>}
          {s.asks.map((a) => {
            const pick = (group?: string) => {
              const { [a.id]: _, ...rest } = picks;
              setPicks(group ? { ...rest, [a.id]: group } : rest);
            };
            const now = a.options.find((o) => o.group === picks[a.id]);
            return (
              <div key={a.id} className="found-album">
                <Art track={now ? { id: now.name, cover: !!now.art, art: now.art } : tracks.get(a.id)} big />
                <div className="names">
                  <strong>{tracks.get(a.id)?.title}</strong><span>{tracks.get(a.id)?.artist}</span>
                  <div className="picks">
                    {a.options.map((o) => <button key={o.group} aria-pressed={now === o} onClick={() => pick(o.group)}>{o.name}{o.year && ` (${o.year})`}</button>)}
                    <button aria-pressed={!now} onClick={() => pick()}>Deixar sem álbum</button>
                  </div>
                </div>
              </div>
            );
          })}
        </>}
      </div>
      {!!s?.total && s.ended && (
        <footer>
          <p>As que não foram achadas continuam em “Sem álbum”.</p>
          {s.found.length + s.asks.length > 0 ? <>
            <button className="text" disabled={busy} onClick={() => void run(() => invoke("album_search_drop"))}>Descartar</button>
            <button className="solid" disabled={busy || !count} onClick={() => void save()}>Guardar {plural(count)}</button>
          </> : <button className="solid" disabled={busy} onClick={() => void run(() => invoke("album_search_drop").then(closeOver))}>Fechar</button>}
        </footer>
      )}
    </main>
  );
}

/** Álbuns, em Configurações. */
export function askForget() {
  ask.set({
    title: "Esquecer os álbuns achados?", value: "", action: "Esquecer", danger: true,
    text: "Os álbuns e as capas que vieram da internet saem do Gambify. O que você definiu à mão e os arquivos das músicas continuam como estão.",
    done: async () => {
      try {
        await invoke("album_forget");
        notify("Os álbuns achados foram esquecidos.");
      } catch (e) {
        return String(e);
      }
    },
  });
}

/** "Sem álbum": marcar várias e definir de uma vez. */
export function Loose({ covered }: { covered: boolean }) {
  const all = useLoose();
  const s = { id: usePart(state, (s) => s.id) };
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
