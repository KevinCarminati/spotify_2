import { invoke } from "@tauri-apps/api/core";
import { ChevronLeft, ChevronRight, ListPlus } from "lucide-react";
import { useEffect, useMemo, useState } from "react";
import { Art, tone } from "./Art";
import { month, MONTHS, startOf, time, type Move, type Song, type Span } from "./month";
import { songMenu } from "./songMenu";
import { fresh } from "./year";
import { YearBanner } from "./Retro";
import { attempt, capital, createList, library, menu, notify, send, showArtist, state, usePart, useValue } from "./store";

const TOP = 5;
const LIST = 25; // quantas entram na playlist do mês

function Moved({ to }: { to: Move }) {
  if (to === null) return null;
  if (to === "new") return <span className="moved new">novo no mês</span>;
  return to ? <span className={to > 0 ? "moved up" : "moved down"}>{to > 0 ? `▲ subiu ${to}` : `▼ caiu ${-to}`}</span> : null;
}

/** Cor da capa da música, ou o tom dela. */
function useColor(song: Song | undefined) {
  const id = song?.track?.id ?? song?.key ?? "";
  const cover = song?.track && (song.track.art ?? song.track.cover);
  const [color, setColor] = useState({ id: "", rgb: [0, 0, 0] });
  useEffect(() => {
    if (!cover) return;
    let live = true;
    invoke<number[] | null>("cover_color", { id }).then((rgb) => live && rgb && setColor({ id, rgb }), () => {});
    return () => void (live = false);
  }, [id, cover]);
  return `rgb(${(color.id === id ? color.rgb : tone(id)).join(" ")})`;
}

export function Sound({ covered, onView }: { covered: boolean; onView: (id: string) => void }) {
  const lib = useValue(library);
  const playing = usePart(state, (s) => s.id);
  const today = new Date();
  const [at, setAt] = useState({ y: today.getFullYear(), m: today.getMonth() });
  const [got, setGot] = useState<{ y: number; m: number; span: Span } | null>(null);
  const [day, setDay] = useState<number | null>(null);
  useEffect(() => {
    let live = true;
    const { y, m } = at;
    // ao trocar de música, a que acabou ainda está sendo gravada
    const wait = got?.y === y && got.m === m ? 800 : 0;
    const t = setTimeout(() => void attempt(invoke<Span>("heard", { before: startOf(y, m - 1), from: startOf(y, m), to: startOf(y, m + 1) }))
      .then((span) => live && span && setGot({ y, m, span })), wait);
    return () => {
      live = false;
      clearTimeout(t);
    };
  }, [at, playing, lib.tracks]);
  const s = useMemo(() => got && month(got.span, got.y, got.m, lib.tracks), [got, lib.tracks]);
  const color = useColor(s?.artists[0]?.song);

  const now = today.getFullYear() * 12 + today.getMonth();
  const here = at.y * 12 + at.m;
  const oldest = got?.span.oldest ? new Date(got.span.oldest * 1000) : today;
  const go = (n: number) => (setDay(null), setAt({ y: Math.floor((here + n) / 12), m: (here + n) % 12 }));
  const name = `${MONTHS[at.m]} de ${at.y}`;
  // em janeiro, a do ano que acabou; nos meses de um ano que já passou, a dele
  const chosen = here === now ? fresh() : at.y < today.getFullYear() ? at.y : null;
  const header = (
    <div className="sound-month">
      <button className="icon" aria-label="Mês anterior" disabled={here <= oldest.getFullYear() * 12 + oldest.getMonth()} onClick={() => go(-1)}><ChevronLeft size={20} /></button>
      <h1 aria-live="polite">{capital(name).slice(0, -1)}</h1>
      <button className="icon" aria-label="Próximo mês" disabled={here >= now} onClick={() => go(1)}><ChevronRight size={20} /></button>
    </div>
  );
  if (!s || !got || got.y !== at.y || got.m !== at.m) return <main className="panel sound" inert={covered}><div>{header}</div></main>;
  if (!s.songs.length) return (
    <main className="panel sound" inert={covered}><div>
      {header}
      {chosen !== null && <YearBanner y={chosen} />}
      <p className="sound-empty">{here === now ? "Ainda não há nada deste mês. Ouça uma música por mais de 30 segundos e ela aparece aqui." : "Nenhuma música tocada neste mês."}</p>
    </div></main>
  );

  const first = s.artists[0];
  const max = Math.max(...s.days);
  const diff = s.previous === null ? 0 : s.total - s.previous;
  const compare = s.previous === null ? "" : Math.abs(diff) < 60 ? `Igual a ${MONTHS[(at.m + 11) % 12]}` : `${time(Math.abs(diff))} a ${diff < 0 ? "menos" : "mais"} que em ${MONTHS[(at.m + 11) % 12]}`;
  const ids = s.songs.flatMap((x) => (x.track && !x.track.missing ? [x.track.id] : []));
  const play = (x: Song) => {
    if (!x.track) return notify("Esta música não está mais na biblioteca.");
    if (x.track.missing) return notify("O arquivo desta música não foi encontrado.");
    send({ cmd: "play", ids, start: ids.indexOf(x.track.id), view: "som" });
  };
  const top = first && s.songs.find((x) => x.key === first.song.key);
  return (
    <main className="panel sound" inert={covered}><div>
      {header}
      {here === now && chosen !== null && <YearBanner y={chosen} />}
      {first && (
        <section className="sound-hero" style={{ "--hero": color } as React.CSSProperties}>
          <div>
            <p>{s.stays ? "Continua sendo o seu artista número 1" : "Seu artista número 1 do mês"}</p>
            <button className="sound-name" onClick={() => showArtist(first.name)}>{first.name}</button>
            <p>{time(first.secs)} juntos. Você tocou mais “{top!.title}”.</p>
          </div>
          <span className="round"><Art track={first.song.track} big /></span>
        </section>
      )}
      <section aria-label="Dia a dia">
        <header><h2>{time(s.total)} de música</h2><span>{day === null ? compare : `Dia ${day + 1}: ${s.days[day] ? time(s.days[day]) : "nada"}`}</span></header>
        <div className="sound-days" onMouseLeave={() => setDay(null)}>
          {s.days.map((v, i) => (
            <button key={i} aria-label={`${i + 1} de ${MONTHS[at.m]}: ${v ? time(v) : "nada"}`} data-top={i === s.best || undefined}
              onMouseEnter={() => setDay(i)} onFocus={() => setDay(i)} onBlur={() => setDay(null)}>
              <i style={{ height: `${v ? Math.max(8, (100 * v) / max) : 3}%` }} />
            </button>
          ))}
        </div>
        <div className="sound-axis" aria-hidden><span>1</span><span>{Math.ceil(s.days.length / 2)}</span><span>{s.days.length}</span></div>
      </section>
      <div className="sound-top">
        <section>
          <h2>Artistas</h2>
          <ol>{s.artists.slice(0, TOP).map((a, i) => (
            <li key={a.key}><button onClick={() => showArtist(a.name)}>
              <span className="n">{i + 1}</span><span className="round"><Art track={a.song.track} /></span>
              <span className="names"><strong>{a.name}</strong><Moved to={s.artistMove(a, i)} /></span><span className="v">{time(a.secs)}</span>
            </button></li>
          ))}</ol>
        </section>
        <section>
          <h2>Músicas</h2>
          <ol>{s.songs.slice(0, TOP).map((x, i) => (
            <li key={x.key}><button title="Tocar" onClick={() => play(x)}
              onContextMenu={(e) => x.track && menu.set({ x: e.clientX, y: e.clientY, items: songMenu([x.track], () => play(x)) })}>
              <span className="n">{i + 1}</span><Art track={x.track} />
              <span className="names"><strong>{x.title}</strong><span>{x.artist} <Moved to={s.songMove(x, i)} /></span></span>
              <span className="v">{x.count} {x.count === 1 ? "vez" : "vezes"}</span>
            </button></li>
          ))}</ol>
        </section>
      </div>
      <section className="sound-facts" aria-label="Curiosidades do mês">
        <p><b>Dia {s.best + 1} foi o mais musical</b>{time(max)} em um dia só.</p>
        <p>{s.streak > 1 ? <><b>{s.streak} dias seguidos</b>Sua maior sequência ouvindo música no mês.</> : <><b>{s.songs.length} {s.songs.length === 1 ? "música diferente" : "músicas diferentes"}</b>Tocadas neste mês.</>}</p>
        <p>{s.met ? <><b>Você conheceu “{s.met.title}”</b>Tocou pela primeira vez neste mês.</> : <><b>{s.hour}h é a sua hora</b>Foi quando você mais ouviu música.</>}</p>
      </section>
      {ids.length > 0 && <button className="soft sound-list" onClick={() => void createList(capital(name).slice(0, -1), ids.slice(0, LIST), onView)}><ListPlus size={17} /> Criar playlist com as mais tocadas</button>}
      {here < now && chosen !== null && <YearBanner y={chosen} />}
    </div></main>
  );
}
