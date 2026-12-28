import { useVirtualizer } from "@tanstack/react-virtual";
import {
  ArrowDownToLine, ArrowLeft, ArrowUpToLine, ChevronDown, ChevronUp, Clock3, Ellipsis, Hash, Heart, ListMinus, ListPlus, Pause, Pencil, Play, RefreshCw, Search, Shuffle, X,
} from "lucide-react";
import { memo, useEffect, useLayoutEffect, useMemo, useRef, useState, type MouseEvent, type PointerEvent } from "react";
import { Art } from "./Art";
import { albumPic, removeFromAlbum, SomeAlbums } from "./Albums";
import { ArtistLinks, artistsOf, everySong } from "./Artists";
import { autoOf, autos, DAYS, emptyText, savedName } from "./autos";
import type { Item } from "./Menu";
import { listActions } from "./Sidebar";
import { editName, songMenu } from "./songMenu";
import {
  addTo, albums, ask, askNewList, closeOver, defining, drag as dragging, everyTick, favorite, FAVORITES, fmt, library, menu, moveIn, notify, plain,
  plural, removeFrom, reorder, rescan, send, showArtist, state, usePart, useValue, type Track,
} from "./store";

const ROW = 56;
const BAR = 104; // altura do topo fixo (.sticky)
const DRAG_START = 5; // quanto o mouse anda até virar arrasto (menos que isso é clique)
const EDGE = 56; // faixa perto das bordas que rola a lista durante o arrasto
type Sort = { by: "num" | "title" | "artist" | "duration"; desc: boolean } | null;
/** `key` diferencia a mesma música repetida na lista; `n` é a posição nela (ou o número da faixa), que não muda ao ordenar a tela */
type Line = { t: Track; key: string; n: number | "–" };

function Equalizer() {
  const ref = useRef<HTMLSpanElement>(null);
  useEffect(() => everyTick(() => {
    for (const bar of ref.current!.children as HTMLCollectionOf<HTMLElement>)
      bar.style.transform = `scaleY(${0.25 + Math.random() * 0.75})`;
  }), []);
  return <span className="eq" ref={ref} aria-label="Tocando"><i /><i /><i /></span>;
}

type RowProps = {
  line: Line; index: number; top: number; selected: boolean; current: boolean; playing: boolean; fav: boolean; note?: string;
  onClick: (e: MouseEvent, l: Line) => void;
  onPlay: (l: Line) => void;
  onMenu: (e: MouseEvent, l: Line) => void;
  onDown: (e: PointerEvent, l: Line) => void;
};

const quiet = (e: { stopPropagation: () => void }) => e.stopPropagation();

const Row = memo(function Row({ line, index, top, selected, current, playing, fav, note, onClick, onPlay, onMenu, onDown }: RowProps) {
  const t = line.t;
  return (
    <div className="row" role="row" aria-rowindex={index + 1} aria-selected={selected} data-current={current || undefined}
      data-missing={t.missing || undefined} style={{ transform: `translateY(${top}px)` }}
      title={t.missing ? "Arquivo não encontrado" : undefined}
      onClick={(e) => onClick(e, line)} onDoubleClick={() => onPlay(line)} onContextMenu={(e) => onMenu(e, line)}
      onPointerDown={(e) => onDown(e, line)}>
      <div className="cell num" role="gridcell">
        {current && playing ? <Equalizer /> : <span className="n">{line.n}</span>}
        <button tabIndex={-1} title={current && playing ? "Pausar" : "Tocar"} onDoubleClick={quiet} onPointerDown={quiet}
          onClick={(e) => { e.stopPropagation(); if (current) send({ cmd: "toggle" }); else onPlay(line); }}>
          {current && playing ? <Pause size={16} fill="currentColor" /> : <Play size={16} fill="currentColor" />}
        </button>
      </div>
      <div className="cell song" role="gridcell"><Art track={t} /><strong>{t.title}</strong></div>
      <div className="cell artist" role="gridcell"><ArtistLinks row text={t.artist} /></div>
      <div className="cell fav" role="gridcell">
        <button tabIndex={-1} aria-pressed={fav} title={fav ? "Tirar das favoritas" : "Favoritar"} onDoubleClick={quiet}
          onPointerDown={quiet} onClick={(e) => { e.stopPropagation(); favorite([t.id], !fav); }}>
          <Heart size={16} fill={fav ? "currentColor" : "none"} />
        </button>
      </div>
      <div className="cell dur" role="gridcell">{note ?? (t.duration > 0 ? fmt(t.duration) : "")}</div>
    </div>
  );
});

/** Com quem o artista divide músicas, as parcerias mais frequentes primeiro. */
function Partners({ tracks, me }: { tracks: Track[]; me: string }) {
  const [more, setMore] = useState(false);
  const all = useMemo(() => {
    const out = new Map<string, { key: string; name: string; count: number; t: Track }>();
    for (const t of tracks)
      for (const { key, name } of artistsOf(t.artist)) {
        if (key === me) continue;
        const p = out.get(key) ?? { key, name, count: 0, t };
        p.count++;
        if (!p.t.cover && t.cover) p.t = t;
        out.set(key, p);
      }
    return [...out.values()].sort((a, b) => b.count - a.count);
  }, [tracks, me]);
  if (!all.length) return null;
  return (
    <section className="partners" aria-label="Canta com">
      <h2>Canta com</h2>
      <div>
        {(more ? all : all.slice(0, PARTNERS)).map((p) => (
          <button key={p.key} title={`${plural(p.count)} juntos`} onClick={() => showArtist(p.name)}>
            <span className="round"><Art track={p.t} /></span>{p.name}<small>{p.count}</small>
          </button>
        ))}
        {all.length > PARTNERS && <button className="rest" onClick={() => setMore(!more)}>{more ? "Mostrar menos" : `Mais ${all.length - PARTNERS}`}</button>}
      </div>
    </section>
  );
}
const PARTNERS = 6;

/** Lista de músicas: a biblioteca, uma playlist, uma lista automática ou a página de um artista ou de um álbum (pelo ID). */
export function TrackList({ view, artist, album, onView, covered }: { view: string; artist?: string; album?: string; onView: (id: string) => void; covered: boolean }) {
  const lib = useValue(library);
  const s = {
    id: usePart(state, (s) => s.id), playing: usePart(state, (s) => s.playing),
    view: usePart(state, (s) => s.view), shuffle: usePart(state, (s) => s.shuffle),
  };
  const [query, setQuery] = useState("");
  const [sort, setSort] = useState<Sort>(null);
  const [sel, setSel] = useState<{ keys: Set<string>; last: string }>({ keys: new Set(), last: "" });
  const [stuck, setStuck] = useState(false);
  /** arrasto que muda a ordem: as linhas que saíram do lugar e a posição (entre as outras) onde vão cair */
  const [moving, setMoving] = useState<{ keys: Set<string>; to: number } | null>(null);
  const [settling, setSettling] = useState(false);
  const scroller = useRef<HTMLDivElement>(null);
  const body = useRef<HTMLDivElement>(null);
  const ghost = useRef<HTMLDivElement>(null);
  const search = useRef<HTMLInputElement>(null);

  const playlist = lib.playlists.find((p) => p.id === view);
  const isLibrary = view === "biblioteca";
  const auto = autoOf(view);
  const lists = useValue(autos);
  const made = auto && lists?.[auto.kind];
  const favorites = view === FAVORITES;
  const me = artist === undefined ? "" : plain(artist);
  const records = useValue(albums);
  const record = album === undefined ? undefined : records?.find((a) => a.id === album);
  const page = artist !== undefined || album !== undefined; // aberta por cima de outra tela
  const ids = useMemo(() => {
    if (artist !== undefined) return everySong(lib).filter((t) => artistsOf(t.artist).some((a) => a.key === me)).map((t) => t.id);
    if (album !== undefined) return record?.songs.map((x) => x.id) ?? [];
    return isLibrary ? lib.order : made?.ids ?? playlist?.tracks ?? [];
  }, [me, isLibrary, lib.order, made?.ids, playlist?.tracks, artist !== undefined && lib, record]);
  const all = useMemo(() => {
    const seen = new Map<string, number>();
    const out: Line[] = [];
    const track = new Map(record?.songs.some((x) => x.n) ? record.songs.map((x) => [x.id, x.n ?? "–"] as const) : []);
    for (const id of ids) {
      const t = lib.tracks.get(id);
      if (!t) continue;
      const n = seen.get(id) ?? 0;
      seen.set(id, n + 1);
      out.push({ t, key: n ? `${id}#${n}` : id, n: track.get(id) ?? out.length + 1 });
    }
    return out;
  }, [ids, lib.tracks, record]);
  const favs = useMemo(() => new Set(lib.playlists.find((p) => p.favorites)?.tracks), [lib.playlists]);

  /** a lista inteira, na ordem da tela */
  const sorted = useMemo(() => {
    let out = all;
    if (sort?.by === "num") out = [...out].reverse();
    else if (sort) {
      const cmp = new Intl.Collator("pt-BR", { numeric: true, sensitivity: "base" }).compare;
      out = [...out].sort(({ t: a }, { t: b }) =>
        (sort.by === "duration" ? a.duration - b.duration : cmp(a[sort.by], b[sort.by]) || cmp(a.title, b.title)) *
        (sort.desc ? -1 : 1));
    }
    return out;
  }, [all, sort]);
  /** o que a busca deixa na tela */
  const rows = useMemo(() => {
    const words = plain(query).split(/\s+/).filter(Boolean);
    if (!words.length) return sorted;
    return sorted.filter(({ t }) => {
      const hay = plain(`${t.artist} ${t.title} ${t.num}`);
      return words.every((w) => hay.includes(w));
    });
  }, [sorted, query]);
  const canMove = !!playlist && !query && !sort;

  /** o que aparece na tela: durante o arrasto, as outras músicas com um vão (null) onde vai cair */
  const shown = useMemo<(Line | null)[]>(() => {
    if (!moving) return rows;
    const rest: (Line | null)[] = rows.filter((l) => !moving.keys.has(l.key));
    rest.splice(moving.to, 0, null);
    return rest;
  }, [rows, moving]);

  const head = useRef<HTMLDivElement>(null);
  const [offset, setOffset] = useState(0);
  useLayoutEffect(() => {
    const el = head.current!;
    const ob = new ResizeObserver(() => setOffset(el.offsetHeight));
    ob.observe(el);
    return () => ob.disconnect();
  }, []);
  const virtual = useVirtualizer({
    count: shown.length,
    getScrollElement: () => scroller.current,
    estimateSize: () => ROW,
    getItemKey: (i) => shown[i]?.key ?? "vao",
    overscan: 6,
    scrollMargin: offset,
    scrollPaddingStart: BAR,
  });

  const total = all.reduce((n, l) => n + l.t.duration, 0);
  const here = s.view === view;
  /** Toca a partir de uma música. Escolhida pela busca, a fila segue com a lista inteira. */
  const play = (line: Line | undefined, list = sorted) => {
    if (!line) return;
    if (line.t.missing) return notify("O arquivo desta música não foi encontrado.");
    const ok = list.filter((l) => !l.t.missing);
    send({ cmd: "play", ids: ok.map((l) => l.t.id), start: Math.max(0, ok.indexOf(line)), view });
  };
  const first = () => rows.find((l) => !l.t.missing);
  const playAll = () => play(first(), rows); // o botão grande toca só o que está na tela
  const picked = () => rows.filter((l) => sel.keys.has(l.key));
  const idsOf = (lines: Line[]) => lines.map((l) => l.t.id);
  const only = (l: Line) => setSel({ keys: new Set([l.key]), last: l.key });

  const why = auto ? "Esta lista se atualiza sozinha. Para escolher a ordem, salve como playlist." : page ? "Para escolher a ordem, use uma playlist." : isLibrary ? "“Todas as músicas” começa pelas mais novas. Para escolher a ordem, use uma playlist."
    : "Limpe a busca e a ordenação para mudar a ordem.";
  const move = (lines: Line[], before: Line | undefined) => {
    if (!canMove) return notify(why);
    if (lines.length) void moveIn(view, idsOf(lines), before?.t.id ?? null);
  };
  /** sobe ou desce a seleção uma posição */
  const nudge = (d: 1 | -1) => {
    const lines = picked();
    if (!lines.length) return;
    const a = rows.indexOf(lines[0]);
    const b = rows.indexOf(lines[lines.length - 1]);
    if (canMove && (d < 0 ? a === 0 : b === rows.length - 1)) return;
    move(lines, d < 0 ? rows[a - 1] : rows[b + 2]);
  };
  const askPosition = (lines: Line[]) => ask.set({
    title: "Mover para posição", label: `Posição, de 1 a ${rows.length}`, value: String(rows.indexOf(lines[0]) + 1),
    action: "Mover", number: { min: 1, max: rows.length },
    done: (v) => {
      const n = Number(v);
      if (!Number.isInteger(n) || n < 1 || n > rows.length) return `use um número de 1 a ${rows.length}`;
      move(lines, rows.filter((l) => !lines.includes(l))[n - 1]);
    },
  });

  // ------------------------------------------------------------- arrastar
  const dragged = useRef(false); // o clique que vem ao soltar não conta
  function down(e: PointerEvent, line: Line) {
    if (e.button || e.ctrlKey || e.shiftKey) return;
    const from = { x: e.clientX, y: e.clientY };
    let lines: Line[] = [];
    let rest = 0;
    let to = 0;
    let home = 0;
    let at = from;
    let over: string | null = null;
    let frame = 0;

    const begin = () => {
      lines = sel.keys.has(line.key) ? picked() : [line];
      if (!sel.keys.has(line.key)) only(line);
      dragged.current = true;
      rest = rows.length - lines.length;
      home = to = rows.slice(0, rows.indexOf(lines[0])).length;
      const label = lines.length > 1 ? plural(lines.length) : line.t.artist ? `${line.t.title} — ${line.t.artist}` : line.t.title;
      dragging.set({ label, over: null });
      if (canMove) setMoving({ keys: new Set(lines.map((l) => l.key)), to });
      frame = requestAnimationFrame(tick);
    };
    const place = () => {
      const list = document.elementFromPoint(at.x, at.y)?.closest<HTMLElement>("[data-list]")?.dataset.list ?? null;
      if (list !== over) dragging.set({ ...dragging.get()!, over: (over = list) });
      if (!canMove) return;
      const box = scroller.current!.getBoundingClientRect();
      const inside = at.x >= box.left && at.x <= box.right;
      const y = Math.min(Math.max(at.y, box.top + BAR), box.bottom - 1) - body.current!.getBoundingClientRect().top;
      const next = inside ? Math.max(0, Math.min(rest, Math.floor(y / ROW))) : home;
      if (next !== to) setMoving({ keys: new Set(lines.map((l) => l.key)), to: (to = next) });
    };
    // perto da borda, a lista rola (mais rápido quanto mais perto); a barra lateral também, para
    // chegar às playlists que não cabem na tela
    const side = document.querySelector(".sidebar ul");
    const tick = () => {
      const bar = side?.getBoundingClientRect();
      if (side && bar && at.x >= bar.left && at.x <= bar.right && at.y >= bar.top - EDGE && at.y <= bar.bottom + EDGE) {
        const go = at.y < bar.top + EDGE / 2 ? at.y - bar.top - EDGE / 2 : at.y > bar.bottom - EDGE / 2 ? at.y - bar.bottom + EDGE / 2 : 0;
        if (go) {
          side.scrollTop += Math.max(-EDGE, Math.min(EDGE, go)) / 6;
          place();
        }
      }
      const el = scroller.current;
      if (!el) return end();
      const box = el.getBoundingClientRect();
      const top = Math.max(box.top, Math.min(box.top + BAR, box.top + offset + BAR - el.scrollTop));
      const inside = at.x >= box.left && at.x <= box.right;
      const push = at.y < top + EDGE ? at.y - top - EDGE : at.y > box.bottom - EDGE ? at.y - box.bottom + EDGE : 0;
      if (inside && push) {
        el.scrollTop += Math.max(-EDGE, Math.min(EDGE, push)) / 3;
        place();
      }
      frame = requestAnimationFrame(tick);
    };
    const onMove = (e: globalThis.PointerEvent) => {
      at = { x: e.clientX, y: e.clientY };
      if (!lines.length) {
        if (Math.hypot(at.x - from.x, at.y - from.y) < DRAG_START) return;
        begin();
      }
      ghostTo(at);
      place();
    };
    const end = () => {
      cancelAnimationFrame(frame);
      removeEventListener("pointermove", onMove);
      removeEventListener("pointerup", drop);
      removeEventListener("pointercancel", end);
      removeEventListener("blur", end);
      removeEventListener("keydown", esc, true);
      if (!lines.length) return;
      dragging.set(null);
      setMoving(null);
      setTimeout(() => (dragged.current = false));
    };
    const drop = () => {
      const target = over;
      const changed = canMove && !target && to !== home;
      if (lines.length && changed) {
        const others = rows.filter((l) => !lines.includes(l));
        const next = [...others.slice(0, to), ...lines, ...others.slice(to)];
        // mostra já na ordem nova; o banco confirma em seguida
        const now = library.get();
        library.set({ ...now, playlists: now.playlists.map((p) => (p.id === view ? { ...p, tracks: idsOf(next) } : p)) });
        void moveIn(view, idsOf(lines), others[to]?.t.id ?? null);
        setSettling(true);
        setTimeout(() => setSettling(false), 200);
      }
      if (lines.length && target && target !== view) void addTo(target, idsOf(lines));
      end();
    };
    const esc = (e: globalThis.KeyboardEvent) => {
      if (e.key !== "Escape" || !lines.length) return;
      e.preventDefault();
      e.stopPropagation();
      end();
    };
    addEventListener("pointermove", onMove);
    addEventListener("pointerup", drop);
    addEventListener("pointercancel", end);
    addEventListener("blur", end);
    addEventListener("keydown", esc, true);
  }
  const last = useRef({ x: 0, y: 0 });
  const ghostTo = (p: { x: number; y: number }) => {
    last.current = p;
    if (ghost.current) ghost.current.style.transform = `translate(${p.x + 14}px, ${p.y + 10}px)`;
  };
  const held = useValue(dragging);
  useLayoutEffect(() => ghostTo(last.current), [!!held]);

  // ------------------------------------------------------------- clique, menu e teclado
  function click(e: { ctrlKey: boolean; shiftKey: boolean }, line: Line) {
    if (dragged.current) return;
    const from = rows.findIndex((l) => l.key === sel.last);
    if (e.shiftKey && from >= 0) {
      const i = rows.indexOf(line);
      setSel({ keys: new Set(rows.slice(Math.min(i, from), Math.max(i, from) + 1).map((l) => l.key)), last: sel.last });
    } else if (e.ctrlKey) {
      const next = new Set(sel.keys);
      if (!next.delete(line.key)) next.add(line.key);
      setSel({ keys: next, last: line.key });
    } else only(line);
  }
  function openMenu(e: MouseEvent, line: Line) {
    const lines = sel.keys.has(line.key) ? picked() : [line];
    if (!sel.keys.has(line.key)) only(line);
    const extra: Item[] = canMove && rows.length > lines.length ? ["---",
      { label: "Mover para o topo", icon: ArrowUpToLine, run: () => move(lines, rows.find((l) => !lines.includes(l))) },
      { label: "Mover para o fim", icon: ArrowDownToLine, run: () => move(lines, undefined) },
      { label: "Mover para posição…", icon: Hash, run: () => askPosition(lines) }] : [];
    if (record) extra.push({ label: "Tirar do álbum", icon: ListMinus, run: () => void removeFromAlbum(lines.map((l) => l.t)) });
    const items = songMenu(lines.map((l) => l.t), () => play(line), view, extra);
    menu.set({ x: e.clientX, y: e.clientY, items });
  }

  // funções estáveis, para as linhas que não mudaram não serem redesenhadas
  const fns = { play, click, openMenu, down };
  const live = useRef(fns);
  live.current = fns;
  const stable = useMemo(() => ({
    onPlay: (l: Line) => live.current.play(l),
    onClick: (e: MouseEvent, l: Line) => live.current.click(e, l),
    onMenu: (e: MouseEvent, l: Line) => live.current.openMenu(e, l),
    onDown: (e: PointerEvent, l: Line) => live.current.down(e, l),
  }), []);

  useEffect(() => setSel({ keys: new Set(), last: "" }), [query, sort]);
  useEffect(() => {
    const find = (e: KeyboardEvent) => {
      if (covered || !e.ctrlKey || e.key.toLowerCase() !== "f") return;
      e.preventDefault();
      search.current?.focus();
      search.current?.select();
    };
    addEventListener("keydown", find);
    return () => removeEventListener("keydown", find);
  }, [covered]);

  const keys = (e: React.KeyboardEvent) => {
    if (e.target !== e.currentTarget) return;
    const at = rows.findIndex((l) => l.key === sel.last);
    if (e.key === "Enter") return play(rows[at]);
    if (e.key === "F2") {
      const one = picked();
      if (one.length !== 1) return notify("Escolha uma música só para editar o nome.");
      return one[0].t.missing ? notify("O arquivo desta música não foi encontrado.") : editName(one[0].t);
    }
    if (e.key === "Delete" && playlist && sel.keys.size) return void removeFrom(view, idsOf(picked()));
    if (e.altKey && (e.key === "ArrowUp" || e.key === "ArrowDown")) {
      e.preventDefault();
      return nudge(e.key === "ArrowUp" ? -1 : 1);
    }
    if (e.ctrlKey && e.key.toLowerCase() === "a") {
      e.preventDefault();
      return setSel({ keys: new Set(rows.map((l) => l.key)), last: sel.last });
    }
    const page = Math.floor((scroller.current?.clientHeight ?? 0) / ROW) - 2;
    const d = { ArrowDown: 1, ArrowUp: -1, PageDown: page, PageUp: -page, Home: -rows.length, End: rows.length }[e.key];
    if (!d || e.ctrlKey || !rows.length) return;
    e.preventDefault();
    const i = Math.min(rows.length - 1, Math.max(0, at + d));
    only(rows[i]);
    virtual.scrollToIndex(i);
  };

  const column = (by: NonNullable<Sort>["by"], label: React.ReactNode, name: string) => (
    <button className={by} title={`Ordenar por ${name}`} role="columnheader"
      aria-sort={sort?.by === by ? (sort.desc ? "descending" : "ascending") : "none"}
      onClick={() => setSort(sort?.by !== by ? { by, desc: false } : sort.desc ? null : { by, desc: true })}>
      {label}{sort?.by === by && (sort.desc ? <ChevronDown size={14} /> : <ChevronUp size={14} />)}
    </button>
  );

  const shuffleAll = () => {
    const ok = rows.filter((l) => !l.t.missing);
    if (!ok.length) return;
    if (!s.shuffle) send({ cmd: "shuffle" });
    play(ok[Math.floor(Math.random() * ok.length)], rows);
  };
  const mine = useMemo(() => {
    if (artist === undefined || !records) return [];
    const own = (a: { artist: string }) => artistsOf(a.artist).some((x) => x.key === me);
    const here = new Set(all.map((l) => l.t.id));
    const has = records.filter((a) => own(a) || a.songs.some((x) => here.has(x.id)));
    return [...has.filter(own), ...has.filter((a) => !own(a))].map((a) => ({ a, own: own(a) }));
  }, [records, all, me]);
  const title = album !== undefined ? record?.name ?? "" : artist !== undefined ? artist : isLibrary ? "Todas as músicas" : favorites ? "Favoritas" : auto?.name ?? playlist?.name ?? "";
  const playingHere = here && s.playing;
  return (
    <main className="panel main" data-auto={auto?.kind} data-stuck={stuck || undefined} inert={covered}>
      <div className="top-band" />
      <div className="scroll" ref={scroller} tabIndex={0} role="grid" aria-label={title} aria-rowcount={rows.length}
        aria-multiselectable onKeyDown={keys} onScroll={(e) => setStuck(e.currentTarget.scrollTop >= offset - 1)}>
        <div ref={head}>
          {page && <button className="icon back" title="Voltar" onClick={closeOver}><ArrowLeft size={22} /></button>}
          <header className="cover" data-artist={page || undefined} data-album={album !== undefined || undefined}>
            {record && <Art track={albumPic(record, lib.tracks)} big />}
            {artist !== undefined && <Art track={(all.find((l) => l.t.cover) ?? all[0])?.t} big />}
            <div>
              <span className="kind">{album !== undefined ? (record?.hand ? "Álbum · definido à mão" : "Álbum") : artist !== undefined ? "Artista" : isLibrary ? "Biblioteca" : auto ? "Lista automática" : "Playlist"}</span>
              <h1 title={title}>{title}</h1>
              {auto && <p className="rule">{auto.rule}</p>}
              <p>{record && <><strong><ArtistLinks text={record.artist} /></strong>{record.year && ` · ${record.year}`}{" · "}</>}{plural(all.length)}{total > 0 && ` · ${fmt(total)}`}</p>
            </div>
          </header>
          {artist !== undefined && <Partners tracks={all.map((l) => l.t)} me={me} />}
          {mine.length > 0 && (
            <section className="artist-albums" aria-label="Álbuns">
              <h2>Álbuns</h2>
              <SomeAlbums items={mine.map((m) => m.a)} note={(a) => (mine.find((m) => m.a === a)!.own ? plural(a.songs.length) : `Participa · ${a.artist}`)} />
            </section>
          )}
        </div>
        <div className="sticky" data-stuck={stuck || undefined}>
          <div className="bar">
            <button className="play large" disabled={!rows.length} title={playingHere ? "Pausar" : "Tocar"}
              onClick={() => (here && s.id ? send({ cmd: "toggle" }) : playAll())}>
              {playingHere ? <Pause size={22} fill="currentColor" /> : <Play size={22} fill="currentColor" className="nudge" />}
            </button>
            {page ? <>
              <button className="icon" title="Tocar em ordem aleatória" disabled={!rows.length} onClick={shuffleAll}><Shuffle size={20} /></button>
              {record && <button className="soft" onClick={() => defining.set({ album: record })}><Pencil size={16} /> Corrigir</button>}
            </> : isLibrary ? (
              <button className="icon" title="Procurar músicas novas na pasta (F5)" onClick={() => void rescan()}><RefreshCw size={18} /></button>
            ) : auto ? all.length > 0 && (
              <button className="soft" onClick={() => askNewList(idsOf(all), onView, savedName(auto.name))}><ListPlus size={17} /> Salvar como playlist</button>
            ) : playlist && (
              <button className="icon" title="Mais opções" aria-haspopup onClick={(e) => {
                const r = e.currentTarget.getBoundingClientRect();
                menu.set({ x: r.left, y: r.bottom + 4, items: listActions(playlist) });
              }}><Ellipsis size={22} /></button>
            )}
            <strong className="mini-title">{title}</strong>
            {sort && playlist && !query && (
              <button className="text keep" title="Gravar a playlist nesta ordem" onClick={() => {
                void reorder(view, playlist.tracks, idsOf(rows)).then((r) => r && notify("Ordem salva.", true));
                setSort(null);
              }}>Salvar ordem</button>
            )}
            <label className="search">
              <Search size={16} />
              <input ref={search} value={query} placeholder="Buscar nesta lista" spellCheck={false}
                onChange={(e) => (setQuery(e.target.value), scroller.current?.scrollTo(0, 0))}
                onKeyDown={(e) => {
                  if (e.key === "Escape") setQuery("");
                  if (e.key === "Enter") play(first());
                }} />
              {query && <button title="Limpar" onClick={() => setQuery("")}><X size={15} /></button>}
            </label>
          </div>
          <div className="columns" role="row">
            <button className="num" title="Inverter a ordem" role="columnheader" aria-sort={sort?.by === "num" ? "descending" : "none"}
              onClick={() => setSort(sort?.by === "num" ? null : { by: "num", desc: true })}>
              #{sort?.by === "num" && <ChevronDown size={14} />}
            </button>
            {column("title", "Título", "título")}
            {column("artist", "Artista", "artista")}
            <span />
            {made?.notes ? <span className="duration">{auto!.kind === "top" ? `${DAYS} dias` : "Última vez"}</span>
              : column("duration", <Clock3 size={15} aria-label="Duração" />, "duração")}
          </div>
        </div>
        <div className="rows" ref={body} data-moving={moving || settling ? "" : undefined} style={{ height: rows.length * ROW }}>
          {virtual.getVirtualItems().map((v) => {
            const line = shown[v.index];
            const top = v.start - offset;
            if (!line) return <div key="vao" className="gap" style={{ transform: `translateY(${top}px)` }} />;
            const current = line.t.id === s.id;
            return (
              <Row key={line.key} line={line} index={v.index} top={top} selected={sel.keys.has(line.key)}
                current={current} playing={current && s.playing} fav={favs.has(line.t.id)} note={made?.notes?.get(line.t.id)} {...stable} />
            );
          })}
        </div>
        {lib.ready && !rows.length && (!auto || made) && (
          <div className="empty">
            {query ? <p>Nada encontrado para “{query}”.</p>
              : auto ? <p>{emptyText(auto.kind)}</p>
              : album !== undefined ? <p>Este álbum não tem mais músicas.</p>
              : artist !== undefined ? <p>Nenhuma música deste artista.</p>
              : !isLibrary ? (
                <>
                  <p>{favorites ? "Clique no coração de uma música para ela aparecer aqui." : "Esta playlist está vazia. Arraste músicas até ela na barra lateral."}</p>
                  <button className="solid" onClick={() => onView("biblioteca")}>Ver todas as músicas</button>
                </>
              )
              : <p>{lib.folder ? "Nenhuma música encontrada nas suas pastas." : "Escolha a pasta das suas músicas em Configurações, no fim da barra lateral."}</p>}
          </div>
        )}
      </div>
      {held && <div className="ghost" ref={ghost}>{held.label}</div>}
    </main>
  );
}
