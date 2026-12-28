import {
  Heart, MicVocal, PanelRight, Pause, PictureInPicture2, Play, Repeat, Repeat1, Shuffle, SkipBack, SkipForward, Volume1, Volume2, VolumeX,
} from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { Art } from "./Art";
import { ArtistLinks } from "./Artists";
import { Slider } from "./Slider";
import { everyTick, FAVORITES, favorite, fmt, lastPlace, library, lyricsAt, position, send, showLyrics, showMini, state, useValue } from "./store";

function Clock({ drag }: { drag: number | null }) {
  const ref = useRef<HTMLSpanElement>(null);
  const s = useValue(state);
  useEffect(() => {
    const draw = () => {
      if (ref.current) ref.current.textContent = fmt(drag === null ? position() : drag * s.duration);
    };
    draw();
    if (!s.playing || drag !== null) return;
    return everyTick(draw);
  }, [s, drag]);
  return <span className="time" ref={ref} />;
}

export function PlayerBar({ panel, onPanel }: { panel: boolean; onPanel: () => void }) {
  const s = useValue(state);
  const lib = useValue(library);
  const track = lib.tracks.get(s.id ?? "");
  const fav = !!track && !!lib.playlists.find((p) => p.id === FAVORITES)?.tracks.includes(track.id);
  const [drag, setDrag] = useState<number | null>(null);
  const lyrics = useValue(lyricsAt);
  const vol = s.muted ? 0 : s.volume;
  const Vol = vol === 0 ? VolumeX : vol < 0.5 ? Volume1 : Volume2;
  const repeatLabel = { off: "Repetir: desligado", all: "Repetir a lista", one: "Repetir a música" }[s.repeat];

  return (
    <footer className="player">
      <div className="now">
        {track && (
          <>
            <Art track={track} />
            <div className="names">
              <strong title={track.title}>{track.title}</strong>
              <span title={track.artist}><ArtistLinks text={track.artist} /></span>
            </div>
            <button className="icon" aria-pressed={fav} title={fav ? "Tirar das favoritas" : "Favoritar"}
              onClick={() => favorite([track.id], !fav)}>
              <Heart size={18} fill={fav ? "currentColor" : "none"} />
            </button>
          </>
        )}
      </div>
      <div className="controls">
        <div className="buttons">
          <button className="icon" aria-pressed={s.shuffle} title="Aleatório" onClick={() => send({ cmd: "shuffle" })}>
            <Shuffle size={18} />
          </button>
          <button className="icon" title="Anterior (Ctrl+←)" disabled={!track} onClick={() => send({ cmd: "prev" })}>
            <SkipBack size={20} fill="currentColor" />
          </button>
          <button className="play" title={s.playing ? "Pausar (Espaço)" : "Tocar (Espaço)"} disabled={!track}
            onClick={() => send({ cmd: "toggle" })}>
            {s.playing ? <Pause size={20} fill="currentColor" /> : <Play size={20} fill="currentColor" className="nudge" />}
          </button>
          <button className="icon" title="Próxima (Ctrl+→)" disabled={!track} onClick={() => send({ cmd: "next" })}>
            <SkipForward size={20} fill="currentColor" />
          </button>
          <button className="icon" aria-pressed={s.repeat !== "off"} title={repeatLabel} onClick={() => send({ cmd: "repeat" })}>
            {s.repeat === "one" ? <Repeat1 size={18} /> : <Repeat size={18} />}
          </button>
        </div>
        <div className="progress">
          <Clock drag={drag} />
          <Slider label="Progresso" text={`${fmt(position())} de ${fmt(s.duration)}`} live={s.playing}
            value={() => (s.duration > 0 ? position() / s.duration : 0)} disabled={!track || !s.duration}
            step={s.duration ? 5 / s.duration : 0} onDrag={setDrag}
            onChange={(v) => send({ cmd: "seek", pos: v * s.duration })} />
          <span className="time">{fmt(s.duration)}</span>
        </div>
      </div>
      <div className="extras">
        <button className="icon" aria-pressed={!!lyrics} title={lyrics ? "Fechar a letra (Ctrl+L)" : "Letra (Ctrl+L)"}
          onClick={() => showLyrics(lyrics ? null : lastPlace())}>
          <MicVocal size={19} />
        </button>
        <button className="icon" title={s.muted ? "Ativar o som" : "Mudo"} onClick={() => send({ cmd: "mute" })}>
          <Vol size={19} />
        </button>
        <Slider label="Volume" text={`${Math.round(vol * 100)}%`} value={vol} step={0.05} percent
          onDrag={(v) => v !== null && send({ cmd: "volume", value: v })}
          onChange={(value) => send({ cmd: "volume", value })} />
        <button className="icon" title="Mini player (Ctrl+M)" disabled={!track} onClick={() => void showMini(true)}>
          <PictureInPicture2 size={19} />
        </button>
        <button className="icon" aria-pressed={panel} title="Tocando agora" onClick={onPanel}>
          <PanelRight size={19} />
        </button>
      </div>
    </footer>
  );
}
