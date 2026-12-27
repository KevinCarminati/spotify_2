import { invoke } from "@tauri-apps/api/core";
import { Check, Search, X } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { confirmReplace, Lines, useCurrentLine, type Line } from "./Lyrics";
import { capital, fmt, library, notify, send, state, useValue } from "./store";

type Found = {
  track: string; artist: string; album: string; duration: number; instrumental: boolean;
  synced: string | null; plain: string | null; same: boolean; lines: Line[];
};

/** Buscar a letra no LRCLIB. A prévia acompanha a música, para conferir se os tempos batem. */
export function LyricsSearch({ id, onClose }: { id: string; onClose: () => void }) {
  const ref = useRef<HTMLDialogElement>(null);
  const track = library.get().tracks.get(id);
  const [query, setQuery] = useState([track?.artist, track?.title].filter(Boolean).join(" "));
  const [found, setFound] = useState<Found[]>([]);
  const [status, setStatus] = useState("Buscando…");
  const [at, setAt] = useState(0);
  const turn = useRef(0);
  const s = useValue(state);
  const chosen = found[at];
  const playing = s.id === id;
  const now = useCurrentLine(chosen?.lines ?? NONE, 0, playing && !!chosen?.synced);

  const search = async (text: string | null) => {
    const mine = ++turn.current;
    setStatus("Buscando…");
    setFound([]);
    try {
      const r = await invoke<Found[]>("lyrics_search", { id, query: text });
      if (mine !== turn.current) return;
      setFound(r);
      setAt(0);
      setStatus(r.length ? "" : "Nada encontrado. Tente só o título, ou o nome do artista escrito de outro jeito.");
    } catch (e) {
      if (mine === turn.current) setStatus(capital(e));
    }
  };
  useEffect(() => {
    ref.current!.showModal();
    ref.current!.querySelector("input")!.focus();
    void search(null);
  }, []);

  const use = async (f: Found) => {
    const old = await invoke<{ lines?: Line[]; edited: boolean }>("lyrics_of", { id }).catch(() => null);
    const { same: _, lines: __, ...rest } = f;
    confirmReplace({ has: !!old?.lines, edited: !!old?.edited }, () =>
      invoke("lyrics_use", { id, found: rest }).then(() => {
        notify("Letra guardada ao lado da música.");
        onClose();
      }));
  };

  return (
    <dialog ref={ref} className="search-lyrics" aria-label="Buscar letra" onClose={onClose}
      onKeyDown={(e) => e.stopPropagation()} onPointerDown={(e) => e.target === ref.current && onClose()}>
      <div className="search-inner">
        <header><h2>Buscar letra</h2><button className="icon" title="Fechar" onClick={onClose}><X size={19} /></button></header>
        <form onSubmit={(e) => { e.preventDefault(); if (query.trim()) void search(query.trim()); }}>
          <label className="search"><Search size={16} />
            <input value={query} aria-label="Música e artista" spellCheck={false} onChange={(e) => setQuery(e.target.value)} />
          </label>
          <button className="solid">Buscar</button>
        </form>
        <div className="results">
          <div className="found" role="listbox" aria-label="Resultados">
            {status && <p className="hint" role="status">{status}</p>}
            {found.map((f, i) => (
              <button key={i} role="option" aria-selected={i === at} onClick={() => setAt(i)} onDoubleClick={() => void use(f)}>
                <span className="names">
                  <strong>{f.track}</strong><span>{[f.artist, f.album].filter(Boolean).join(" · ")}</span>
                  <span>{f.synced ? "Sincronizada" : "Só texto"}</span>
                </span>
                <span className={f.same ? "same" : "time"} title={f.same ? "Mesma duração do seu arquivo" : undefined}>
                  {f.same && <Check size={14} />}{f.duration > 0 && fmt(f.duration)}
                </span>
              </button>
            ))}
          </div>
          <div className="preview">
            {chosen && <Lines key={at} lines={chosen.lines} synced={!!chosen.synced} now={now}
              onPick={playing && chosen.synced ? (l) => l.t !== null && send({ cmd: "seek", pos: l.t }) : undefined} />}
          </div>
        </div>
        <footer>
          <p>{chosen?.synced && playing ? "Clique numa frase para conferir se o tempo bate." : ""}</p>
          <button className="solid" disabled={!chosen} onClick={() => chosen && void use(chosen)}>Usar esta letra</button>
        </footer>
      </div>
    </dialog>
  );
}
const NONE: Line[] = [];
