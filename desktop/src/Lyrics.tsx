import { invoke } from "@tauri-apps/api/core";
import {
  Ellipsis, FileUp, Languages, LocateFixed, Maximize2, Minimize2, PanelRightClose, PanelRightOpen, Pencil, Search, X,
} from "lucide-react";
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { Art } from "./Art";
import type { Item } from "./Menu";
import {
  ask, attempt, capital, editing, lastPlace, library, lyricsSearch, lyricsVersion, menu, notify, position, prefs, send, setPrefs,
  showLyrics, state, usePart, useValue, type Place, type Prefs,
} from "./store";

export type Line = { t: number | null; text: string; tr?: string };
type View = {
  synced?: boolean; offset?: number; lines?: Line[];
  langs: [string, string][]; note: string | null; edited: boolean; auto: string | null;
};

/** Frase atual. Em vez de conferir o tempo todo, agenda para a hora exata da próxima frase. */
export function useCurrentLine(lines: Line[], offset: number, active: boolean) {
  const s = useValue(state);
  const [now, setNow] = useState(-1);
  useEffect(() => {
    if (!active) return setNow(-1);
    let timer = 0;
    const update = () => {
      const p = position() + offset + 0.02;
      let i = -1;
      while (i + 1 < lines.length && (lines[i + 1].t ?? Infinity) <= p) i++;
      setNow(i);
      const next = lines[i + 1]?.t;
      if (s.playing && next != null) timer = window.setTimeout(update, Math.max(20, Math.min(60_000, (next - p + 0.02) * 1000)));
    };
    update();
    return () => clearTimeout(timer);
  }, [lines, offset, active, s]);
  return now;
}

/**
 * As frases. Começa no topo e, quando a atual chega perto do meio, passa a rolar com ela; se a pessoa rolar, para de acompanhar até
 * ela clicar numa frase ou em "Voltar à frase atual".
 */
export function Lines({ lines, synced, now, onPick }: { lines: Line[]; synced: boolean; now: number; onPick?: (l: Line) => void }) {
  const box = useRef<HTMLDivElement>(null);
  const [free, setFree] = useState(false);
  const first = useRef(true);
  const center = useCallback((smooth: boolean) => {
    const el = box.current;
    const line = el?.querySelector<HTMLElement>("[data-now]") ?? el?.querySelector<HTMLElement>(".line");
    if (!el || !line) return;
    const top = line.offsetTop + line.offsetHeight / 2 - el.clientHeight * 0.42;
    const calm = matchMedia("(prefers-reduced-motion: reduce)").matches;
    el.scrollTo({ top, behavior: smooth && !calm ? "smooth" : "instant" });
  }, []);
  useLayoutEffect(() => {
    first.current = true;
    setFree(false);
    if (!synced) box.current!.scrollTop = 0;
  }, [lines]);
  useLayoutEffect(() => {
    if (!synced || free) return;
    center(!first.current);
    first.current = false;
  }, [now, lines, free]);
  useEffect(() => {
    const ob = new ResizeObserver(() => synced && !free && center(false));
    ob.observe(box.current!);
    return () => ob.disconnect();
  }, [synced, free]);

  const release = () => synced && setFree(true);
  return (
    <div className="lines-wrap">
      <div className="lines" ref={box} data-synced={synced || undefined} tabIndex={-1} onWheel={release} onTouchMove={release}>
        {lines.map((l, i) => {
          const words = <>{l.text || (synced ? "♪" : "\u00a0")}{l.tr && <small>{l.tr}</small>}</>;
          const past = synced && i < now ? "" : undefined;
          return onPick && l.t !== null ? (
            <button key={i} className="line" data-past={past} data-now={i === now ? "" : undefined}
              aria-current={i === now || undefined} onClick={() => (setFree(false), onPick(l))}>{words}</button>
          ) : (
            <p key={i} className="line" data-past={past} data-now={i === now ? "" : undefined}>{words}</p>
          );
        })}
      </div>
      {free && <button className="resync" onClick={() => setFree(false)}><LocateFixed size={15} /> Voltar à frase atual</button>}
    </div>
  );
}

/** Pergunta antes de gravar por cima de uma letra; mais forte se ela foi feita à mão. */
export function confirmReplace(view: { has: boolean; edited: boolean }, save: () => Promise<unknown>) {
  if (!view.has) return void attempt(save());
  ask.set({
    title: "Substituir a letra?", value: "", action: "Substituir",
    text: view.edited
      ? "Você editou esta letra à mão. Se substituir, o texto e os tempos que você marcou serão perdidos."
      : "Esta música já tem uma letra. Ela será trocada pela nova.",
    done: () => save().then(() => undefined, String),
  });
}

/** A letra da música. Nunca devolve a da anterior: enquanto a nova não chega, null. */
export function useLyrics(id: string | null) {
  const version = useValue(lyricsVersion);
  const [got, setGot] = useState<{ id: string; view?: View; error?: string } | null>(null);

  useEffect(() => {
    if (!id) return setGot(null);
    let live = true;
    invoke<View>("lyrics_of", { id }).then(
      (view) => live && setGot({ id, view }),
      (e) => live && setGot({ id, error: capital(e) }));
    return () => void (live = false);
  }, [id, version]);
  return got && got.id === id ? got : null;
}

export function LyricsPanel({ place }: { place: Place }) {
  const id = usePart(state, (s) => s.id);
  const track = useValue(library).tracks.get(id ?? "");
  const pref = useValue(prefs);
  const ready = useLyrics(id);
  const view = ready?.view;
  const lines = view?.lines ?? NONE;
  const now = useCurrentLine(lines, view?.offset ?? 0, !!view?.synced);
  const online = pref.lyricsSearch !== "off";
  const pick = (l: Line) => l.t !== null && send({ cmd: "seek", pos: Math.max(0, l.t - (view?.offset ?? 0)) });

  const importFile = async () => {
    if (!id) return;
    const file = await attempt(invoke<[string, string] | null>("lyrics_pick", { id }));
    if (!file) return;
    confirmReplace({ has: !!view?.lines, edited: !!view?.edited }, () =>
      invoke("lyrics_write", { id, text: file[1] }).then(() => notify(`Letra importada de “${file[0]}”.`)));
  };
  const languages = (): Item[] => [
    { label: "Sem tradução", on: !pref.translation, run: () => void setPrefs({ translation: "" }) },
    ...(view?.langs ?? []).map(([code, name]) => ({
      label: name, on: pref.translation === code, run: () => void setPrefs({ translation: code }),
    })),
    ...(view?.langs.length ? [] : ["---" as const, { label: "Esta música não tem tradução", off: true, run: () => {} }]),
  ];
  const mode = (m: Prefs["lyricsSearch"], label: string): Item =>
    ({ label, on: pref.lyricsSearch === m, run: () => void setPrefs({ lyricsSearch: m }) });
  const edit = () => {
    if (full) showLyrics(lastPlace()); // o editor usa a janela normal
    editing.set(id);
  };
  const more = (): Item[] => [
    { label: view?.lines ? "Editar letra" : "Escrever letra", icon: Pencil, off: !track || track.missing, run: edit },
    { label: "Importar arquivo de letra…", icon: FileUp, off: !track || track.missing, run: () => void importFile() },
    { label: "Busca online", icon: Search, items: [
      mode("manual", "Só quando eu clicar"), mode("auto", "Automática, ao tocar"), mode("off", "Desativada"),
    ] },
  ];
  const drop = (items: Item[]) => (e: React.MouseEvent) => {
    const r = e.currentTarget.getBoundingClientRect();
    menu.set({ x: r.left, y: r.bottom + 4, items });
  };
  const side = place === "side";
  const full = place === "full";
  const translated = !!pref.translation && !!view?.langs.some(([c]) => c === pref.translation);

  return (
    <section className="panel lyrics" data-place={place} aria-label="Letra">
      <header>
        {side && track && (
          <div className="lyrics-song"><Art track={track} /><div className="names"><strong>{track.title}</strong><span>{track.artist}</span></div></div>
        )}
        <div className="tools">
          <button className="icon" title="Tradução" aria-haspopup aria-pressed={translated} disabled={!view?.lines} onClick={drop(languages())}>
            <Languages size={18} />
          </button>
          {online && (
            <button className="icon" title="Buscar letra" disabled={!track || track.missing} onClick={() => id && lyricsSearch.set(id)}><Search size={18} /></button>
          )}
          <button className="icon" title="Mais opções" aria-haspopup onClick={drop(more())}><Ellipsis size={19} /></button>
          {!full && (
            <button className="icon" title={side ? "Mostrar no centro" : "Mostrar na lateral"} onClick={() => showLyrics(side ? "center" : "side")}>
              {side ? <PanelRightClose size={18} /> : <PanelRightOpen size={18} />}
            </button>
          )}
          <button className="icon" title={full ? "Sair da tela cheia (Esc)" : "Tela cheia"} onClick={() => showLyrics(full ? lastPlace() : "full")}>
            {full ? <Minimize2 size={18} /> : <Maximize2 size={18} />}
          </button>
          {!full && <button className="icon" title="Fechar a letra (Ctrl+L)" onClick={() => showLyrics(null)}><X size={19} /></button>}
        </div>
      </header>
      <div className="lyrics-body">
        {full && track && (
          <div className="lyrics-cover"><Art track={track} big /><h2>{track.title}</h2><p>{track.artist}</p></div>
        )}
        {view?.lines ? (
          <Lines key={id} lines={view.lines} synced={!!view.synced} now={now} onPick={view.synced ? pick : undefined} />
        ) : (
          <div className="no-lyrics">
            {!track ? <p>Toque uma música para ver a letra.</p>
              : !ready ? null
              : ready.error ? <p>{ready.error}</p>
              : view?.auto === "searching" ? <p>Buscando a letra…</p>
              : <>
                <h3>Esta música ainda não tem letra</h3>
                {view?.auto && <p>{
                  view.auto === "none" ? "A busca automática não encontrou nada."
                    : view.auto === "unsure" ? "A busca automática achou opções, mas nenhuma com certeza. Escolha você."
                    : `A busca automática falhou: ${view.auto}.`}</p>}
                <div className="actions">
                  {online && <button className="solid" onClick={() => lyricsSearch.set(track.id)}>Buscar letra</button>}
                  <button className="text" onClick={edit}>Escrever letra</button>
                  <button className="text" onClick={() => void importFile()}>Importar arquivo</button>
                </div>
              </>}
          </div>
        )}
      </div>
      {translated && view?.note && <p className="lyrics-note">{view.note}</p>}
    </section>
  );
}
const NONE: Line[] = [];
