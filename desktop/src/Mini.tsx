import { invoke } from "@tauri-apps/api/core";
import { Heart, Maximize2, MicVocal, Pause, Pin, Play, SkipBack, SkipForward } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { Art } from "./Art";
import { useCurrentLine, useLyrics, type Line } from "./Lyrics";
import { Slider, turn } from "./Slider";
import { attempt, FAVORITES, favorite, fmt, library, mini, position, send, showMini, state, useValue } from "./store";

const STEP = 0.05; // quanto cada clique da rodinha muda o volume
const NONE: Line[] = [];

/** A frase que está sendo cantada; sem letra sincronizada, o artista. */
function Sung({ id, artist }: { id: string; artist: string }) {
  const view = useLyrics(id)?.view;
  const lines = view?.synced ? view.lines ?? NONE : NONE;
  const now = useCurrentLine(lines, view?.offset ?? 0, lines.length > 0);
  const line = lines[now];
  return line ? <span className="sung" title={line.text}>{line.text || "♪"}</span> : <span title={artist}>{artist}</span>;
}

/** A janela pequena, por cima dos outros programas. O tamanho e o lugar dela são do Rust (mini.rs). */
export function MiniPlayer({ pin }: { pin: boolean }) {
  const s = useValue(state);
  const lib = useValue(library);
  const track = lib.tracks.get(s.id ?? "");
  const fav = !!track && !!lib.playlists.find((p) => p.id === FAVORITES)?.tracks.includes(track.id);
  const [lyrics, setLyrics] = useState(localStorage.getItem("mini-letra") === "1");
  const [volume, setVolume] = useState({ at: 0, show: false });
  const asked = useRef<number | null>(null); // a rodinha gira mais rápido do que o player responde
  const turned = useRef(0);
  const timer = useRef(0);
  const from = useRef<{ x: number; y: number } | null>(null);
  useEffect(() => () => clearTimeout(timer.current), []);

  const wheel = (e: React.WheelEvent) => {
    if (e.ctrlKey || !e.deltaY) return;
    const to = turn(e, turned, asked.current ?? (s.muted ? 0 : s.volume), STEP);
    if (to === null) return;
    asked.current = Math.min(1, Math.max(0, to));
    send({ cmd: "volume", value: asked.current });
    setVolume({ at: asked.current, show: true });
    clearTimeout(timer.current);
    timer.current = window.setTimeout(() => (setVolume((v) => ({ ...v, show: false })), (asked.current = null), (turned.current = 0)), 900);
  };
  const toggleLyrics = () => (localStorage.setItem("mini-letra", lyrics ? "0" : "1"), setLyrics(!lyrics));
  const free = (e: { target: EventTarget }) => !(e.target as Element).closest("button, .slider");
  return (
    <main className="mini" aria-label="Mini player" onWheel={wheel}
      onDoubleClick={(e) => free(e) && void showMini(false)}
      onPointerDown={(e) => (from.current = !e.button && free(e) ? { x: e.clientX, y: e.clientY } : null)}
      onPointerUp={() => (from.current = null)}
      onPointerMove={(e) => {
        // só depois de andar um pouco: senão, os dois cliques para voltar não chegariam aqui
        if (!from.current || !(e.buttons & 1) || Math.hypot(e.clientX - from.current.x, e.clientY - from.current.y) < 4) return;
        from.current = null;
        void invoke("mini_drag");
      }}>
      <Art track={track} big />
      <div className="mini-side">
        <div className="mini-top">
          <div className="names">
            <strong title={track?.title}>{track?.title ?? "Nada tocando"}</strong>
            {track && (lyrics ? <Sung id={track.id} artist={track.artist} /> : <span title={track.artist}>{track.artist}</span>)}
          </div>
          <button className="icon" aria-pressed={pin} title={pin ? "Sempre por cima: ligado" : "Sempre por cima: desligado"}
            onClick={() => void attempt(invoke("mini_pin", { on: !pin }).then(() => mini.set({ ...mini.get()!, pin: !pin })))}>
            <Pin size={16} fill={pin ? "currentColor" : "none"} />
          </button>
          <button className="icon" title="Voltar para o app (Ctrl+M)" onClick={() => void showMini(false)}><Maximize2 size={16} /></button>
        </div>
        <div className="mini-low">
          <button className="icon" title="Anterior (Ctrl+←)" disabled={!track} onClick={() => send({ cmd: "prev" })}><SkipBack size={18} fill="currentColor" /></button>
          <button className="play" title={s.playing ? "Pausar (Espaço)" : "Tocar (Espaço)"} disabled={!track} onClick={() => send({ cmd: "toggle" })}>
            {s.playing ? <Pause size={18} fill="currentColor" /> : <Play size={18} fill="currentColor" className="nudge" />}
          </button>
          <button className="icon" title="Próxima (Ctrl+→)" disabled={!track} onClick={() => send({ cmd: "next" })}><SkipForward size={18} fill="currentColor" /></button>
          <button className="icon away" aria-pressed={lyrics} title={lyrics ? "Mostrar o artista" : "Mostrar a letra"} onClick={toggleLyrics}><MicVocal size={17} /></button>
          <button className="icon" aria-pressed={fav} title={fav ? "Tirar das favoritas" : "Favoritar"} disabled={!track} onClick={() => favorite([track!.id], !fav)}>
            <Heart size={17} fill={fav ? "currentColor" : "none"} />
          </button>
        </div>
      </div>
      <Slider label="Progresso" text={`${fmt(position())} de ${fmt(s.duration)}`} live={s.playing}
        value={() => (s.duration > 0 ? position() / s.duration : 0)} disabled={!track || !s.duration}
        step={s.duration ? 5 / s.duration : 0} onChange={(v) => send({ cmd: "seek", pos: v * s.duration })} />
      <span className="mini-volume" role="status" data-show={volume.show ? "" : undefined}>Volume {Math.round(volume.at * 100)}%</span>
    </main>
  );
}
