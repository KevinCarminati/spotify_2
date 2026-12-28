import { invoke } from "@tauri-apps/api/core";
import { AudioLines, ChevronRight, Pause, Play, X } from "lucide-react";
import { useEffect, useMemo, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { Art, tone } from "./Art";
import { autos } from "./autos";
import { MONTHS, startOf, time, type Span } from "./month";
import { startSync } from "./Phone";
import { ask, capital, library, linkInfo, retro, send, useValue } from "./store";
import { fresh, top, yearOf, type Year } from "./year";

const nf = (n: number, digits = 0) => n.toLocaleString("pt-BR", { maximumFractionDigits: digits });
const cap = (s: string) => s[0].toUpperCase() + s.slice(1);
const day = (at: number) => `${new Date(at * 1000).getDate()} de ${MONTHS[new Date(at * 1000).getMonth()]}`;
const times = (n: number) => `${nf(n)} ${n === 1 ? "vez" : "vezes"}`;

// ---------------------------------------------------------------- entrada
/** Faixa que abre a retrospectiva. Não aparece se aquele ano tem pouco histórico. */
export function YearBanner({ y }: { y: number }) {
  const { tracks } = useValue(library);
  const heard = useValue(autos);
  const [span, setSpan] = useState<{ y: number; span: Span } | null>(null);
  useEffect(() => {
    let live = true;
    const from = startOf(y, 0);
    invoke<Span>("heard", { before: from, from, to: startOf(y, 12) }).then((span) => live && setSpan({ y, span }), () => {});
    return () => void (live = false);
  }, [y, heard]);
  const year = useMemo(() => (span?.y === y ? yearOf(span.span, y, tracks) : null), [span, y, tracks]);
  if (!year) return null;
  const isNew = y === fresh();
  return (
    <button className="year" onClick={() => open(year)}>
      <strong>{y}</strong>
      <span><b>{isNew ? "Sua retrospectiva chegou." : "Sua retrospectiva."}</b><br />{isNew ? "Veja" : "Reveja"} tudo o que você ouviu no ano.</span>
      <ChevronRight size={26} />
    </button>
  );
}

function open(year: Year) {
  const show = () => {
    // a mais tocada que ainda dá para tocar
    const song = year.songs.find((s) => s.track && !s.track.missing);
    if (song) send({ cmd: "guest", id: song.track!.id });
    retro.set(year);
  };
  const link = linkInfo.get();
  if (!link?.phone || (link.last ?? 0) >= startOf(year.y + 1, 0)) return show();
  ask.set({
    title: "Falta o que você ouviu no celular", value: "", action: "Sincronizar",
    text: `O PC e o celular não sincronizam desde antes do fim de ${year.y}. Sincronize para a retrospectiva contar o ano inteiro.`,
    other: { label: "Ver agora", run: show },
    done: startSync,
  });
}

// ---------------------------------------------------------------- telas
type Kind = "intro" | "total" | "clock" | "quiz" | "artist" | "race" | "song" | "top" | "back" | "end";
/** fundo, tinta e quanto a tela dura (0 = espera o usuário) */
const LOOK: Record<Kind, [string, string, number]> = {
  intro: ["#071c30", "#8ecbff", 6000], total: ["#04231f", "#7fe3cf", 8000], clock: ["#17112f", "#d5cbff", 8000],
  quiz: ["#2a1e02", "#ffd75e", 0], artist: ["#300e07", "#ff9b80", 8000], race: ["#121214", "#f3efe6", 11000],
  song: ["#172108", "#c8f05a", 8000], top: ["#0a2a20", "#d6ffe6", 9000], back: ["#2b1029", "#f3bdf0", 9000], end: ["#0b0b0d", "#f5f5f5", 0],
};
/** telas com um mês em cada doze avos da largura */
const BY_MONTH: Kind[] = ["total", "artist", "song", "back"];
const BASED: Kind[] = ["total", "artist", "back"]; // barras apoiadas embaixo
const RACE = 8200; // quanto dura a disputa
const RAIN = ["#8ecbff", "#7fd6e6", "#7fe3cf", "#9fe8a0", "#c8f05a", "#ffd75e", "#ffb96b", "#ff9b80", "#ff9fb8", "#f3bdf0", "#d5cbff", "#b0cbff"];
const BARS = 52;
type Rgb = [number, number, number];
const rgb = (h: string) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16)) as Rgb;
const css = (c: number[]) => `rgb(${c.map(Math.round).join(" ")})`;

/** Uma barra: centro, tamanho, giro, cor, opacidade e quanto pulsa. */
type Bar = { x: number; y: number; w: number; h: number; r: number; c: Rgb; o: number; p: number };

/** Onde a barra `i` fica em cada tela. */
function place(kind: Kind, i: number, year: Year, W: number, H: number): Bar {
  const [ax, aw, cy, ah] = [W * 0.54, W * 0.4, H * 0.52, H * 0.58];
  const ink = rgb(LOOK[kind][1]);
  const hide: Bar = { x: ax + aw / 2, y: cy, w: 4, h: 0, r: 0, c: ink, o: 0, p: 0 };
  const row = (v: number[], base: boolean, hot = -1, color = ""): Bar => {
    if (i >= v.length) return hide;
    const g = aw / v.length;
    const h = Math.max(g * 0.62, (ah * v[i]) / Math.max(...v, 1e-9));
    const on = i === hot;
    return { x: ax + g * (i + 0.5), y: base ? cy + ah / 2 - h / 2 : cy, w: g * 0.62, h, r: 0, c: on ? rgb(color) : ink, o: hot < 0 || on ? 1 : 0.55, p: 0.05 };
  };
  const floor = (low: number, high: number, turn: number, o: number): Bar => {
    const g = W / BARS;
    return { x: g * (i + 0.5), y: H, w: g * 0.5, h: H * (low + high * (1 + Math.sin(i * turn))), r: 0, c: ink, o, p: 0.5 };
  };
  switch (kind) {
    case "intro": {
      const v = [0.42, 0.74, 1, 0.7, 0.38];
      const g = aw / 5;
      return i > 4 ? hide : { x: ax + g * (i + 0.5), y: cy, w: g * 0.52, h: ah * v[i], r: 0, c: ink, o: 1, p: 0.24 };
    }
    case "total": return row(year.months, true, year.peak, "#ff8f70");
    case "clock": {
      if (i > 23) return hide;
      const size = Math.min(aw, ah), turn = (i / 24) * Math.PI * 2 - Math.PI / 2, on = i === year.hour;
      const h = 8 + (size * 0.36 * year.hours[i]) / year.hours[year.hour], far = size * 0.2 + h / 2;
      return { x: ax + aw / 2 + Math.cos(turn) * far, y: cy + Math.sin(turn) * far, w: size * 0.036, h, r: turn + Math.PI / 2, c: on ? rgb("#ffd75e") : ink, o: on ? 1 : 0.6, p: 0.05 };
    }
    case "quiz": return floor(0.05, 0.06, 1.7, 0.16);
    case "artist": return row(year.artists[0].months, true, top(year.artists[0].months), "#ffffff");
    case "song": return row(year.weeks, false);
    case "back": return row(year.back!.weeks, true);
    case "end": return floor(0.04, 0.05, 0.9, 0.14);
    default: return { ...hide, x: (W * (i + 0.5)) / BARS, y: H };
  }
}

/** Cor da barra de cada artista: a da capa, escura o bastante para o nome branco. */
function useColors(year: Year) {
  const tracks = year.artists.map((a) => a.song.track);
  // sem capa, cada um fica com um tom diferente
  const own = useMemo(() => tracks.reduce<number[][]>((used, t, i) => {
    let n = 0, c = tone(t?.id ?? year.artists[i].key);
    while (used.includes(c)) c = tone(year.artists[i].key + n++);
    return [...used, c];
  }, []), [year]);
  const [colors, set] = useState(() => own.map(dim));
  useEffect(() => {
    let live = true;
    const cover = (t: (typeof tracks)[number], i: number) =>
      t?.cover && tracks.findIndex((x) => x?.id === t.id) === i ? invoke<number[] | null>("cover_color", { id: t.id }).catch(() => null) : null;
    void Promise.all(tracks.map(cover)).then((all) => live && set(all.map((c, i) => dim(c ?? own[i]))));
    return () => void (live = false);
  }, [year]);
  return colors;
}
function dim(c: number[]) {
  const light = (0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]) / 255;
  const by = light > 0.36 ? 0.36 / light : 1;
  const out = c.map((v) => v * by);
  return css(Math.max(...out) < 60 ? out.map((v) => v + 45) : out); // capa quase preta: some no fundo
}

export function Retro({ year }: { year: Year }) {
  const box = useRef<HTMLDialogElement>(null), canvas = useRef<HTMLCanvasElement>(null), prog = useRef<HTMLDivElement>(null);
  const raceBox = useRef<HTMLDivElement>(null), when = useRef<HTMLDivElement>(null), count = useRef<HTMLDivElement>(null);
  const [first, song] = [year.artists[0], year.songs[0]];
  const best = top(first.months);
  const kinds = useMemo(() => (["intro", "total", "clock", "quiz", "artist", "race", "song", "top", "back", "end"] as Kind[]).filter((k) =>
    k === "quiz" ? year.artists.length > 2 : k === "race" ? year.artists.length > 1 : k === "top" ? year.songs.length > 1 : k !== "back" || !!year.back), [year]);
  const options = useMemo(() => year.artists.slice(0, 4).map((a) => ({ a, n: Math.random() })).sort((x, y) => x.n - y.n).map((x) => x.a), [year]);
  const [at, setAt] = useState(0);
  const [paused, setPaused] = useState(false);
  const [answer, setAnswer] = useState<string | null>(null);
  const [saved, setSaved] = useState("");
  const colors = useColors(year);
  const still = useMemo(() => matchMedia("(prefers-reduced-motion: reduce)").matches, []);
  const music = year.songs.find((s) => s.track && !s.track.missing);
  const live = useRef({ at, paused, age: 0 });
  live.current.at = at;
  live.current.paused = paused;
  const kind = kinds[at];

  const pause = (on: boolean) => {
    setPaused(on);
    if (music) send({ cmd: on ? "pause" : "resume" });
  };
  const go = (n: number) => {
    if (n < 0 || n >= kinds.length) return;
    live.current.age = 0;
    if (kinds[n] === "quiz") setAnswer(null);
    setAt(n);
    if (live.current.paused) pause(false);
  };
  const next = useRef(go);
  next.current = go;
  const close = () => retro.set(null);

  useEffect(() => {
    box.current!.showModal();
    box.current!.focus(); // as setas já funcionam, sem nenhum botão marcado
    return () => void (music && send({ cmd: "guestEnd" }));
  }, []);

  // depois do palpite, um instante para ver se acertou
  useEffect(() => {
    if (!answer || kind !== "quiz") return;
    const t = setTimeout(() => next.current(live.current.at + 1), 1300);
    return () => clearTimeout(t);
  }, [answer, kind]);

  useEffect(() => {
    const cv = canvas.current!, cx = cv.getContext("2d")!;
    const bars = Array.from({ length: BARS }, (): Bar => ({ x: 0, y: 0, w: 0, h: 0, r: 0, c: rgb("#8ecbff"), o: 0, p: 0 }));
    let bg = rgb(LOOK.intro[0]) as number[], last = performance.now(), frame = 0;
    const row: number[] = [];
    const race = (age: number) => {
      const area = raceBox.current!;
      const [wide, tall] = [area.clientWidth * 0.84, area.clientHeight];
      const f = still ? 11 : Math.min(11, Math.max(0, (age / RACE) * 11.6)), m = Math.floor(f);
      const value = year.artists.map((a) => a.months.slice(0, m + 1).reduce((x, y) => x + y, 0) + (m < 11 ? (f - m) * a.months[m + 1] : 0));
      const most = Math.max(...value, 1), order = value.map((_, i) => i).sort((a, b) => value[b] - value[a]);
      [...area.children].forEach((d, i) => {
        const y = (order.indexOf(i) * tall) / 5, el = d as HTMLElement;
        row[i] = row[i] === undefined || age < 60 ? y : row[i] + (y - row[i]) * 0.16;
        el.style.transform = `translateY(${row[i]}px)`;
        el.style.width = `${Math.max(190, (wide * value[i]) / most)}px`;
        el.lastElementChild!.textContent = `${nf(Math.round(value[i] / 60))} min`;
      });
      when.current!.textContent = cap(MONTHS[Math.round(f)]).slice(0, 3);
    };
    const labels = (kind: Kind, age: number, W: number, H: number) => {
      const a = still ? 1 : Math.min(1, Math.max(0, (age - 700) / 500));
      if (!a) return;
      const [ax, aw, cy, ah] = [W * 0.54, W * 0.4, H * 0.52, H * 0.58];
      Object.assign(cx, { globalAlpha: a * 0.85, fillStyle: LOOK[kind][1], textAlign: "center", font: '600 13px "Segoe UI", sans-serif' });
      if (BY_MONTH.includes(kind)) MONTHS.forEach((m, i) => cx.fillText(m.slice(0, 3), ax + (aw / 12) * (i + 0.5), cy + ah / 2 + 25));
      if (kind === "clock") for (const h of [0, 6, 12, 18]) {
        const turn = (h / 24) * Math.PI * 2 - Math.PI / 2, far = Math.min(aw, ah) * 0.2 - 16;
        cx.fillText(`${h}h`, ax + aw / 2 + Math.cos(turn) * far, cy + Math.sin(turn) * far + 4);
      }
      cx.globalAlpha = 1;
    };
    const draw = (now: number) => {
      frame = requestAnimationFrame(draw);
      const s = live.current, kind = kinds[s.at], dt = Math.min(600, now - last);
      last = now;
      if (!s.paused) s.age += dt;
      const { clientWidth: W, clientHeight: H } = cv, q = devicePixelRatio || 1;
      if (cv.width !== Math.round(W * q) || cv.height !== Math.round(H * q)) [cv.width, cv.height] = [Math.round(W * q), Math.round(H * q)];
      cx.setTransform(q, 0, 0, q, 0, 0);
      const to = rgb(LOOK[kind][0]), step = still ? 1 : 1 - Math.exp(-dt / 140);
      bg = bg.map((v, i) => v + (to[i] - v) * step);
      cx.fillStyle = css(bg);
      cx.fillRect(0, 0, W, H);
      bars.forEach((b, i) => {
        const t = place(kind, i, year, W, H), lag = still ? 1 : 1 - Math.exp(-dt / (130 + (i % 13) * 14));
        const turn = Math.atan2(Math.sin(t.r - b.r), Math.cos(t.r - b.r));
        b.r += turn * lag;
        for (const p of ["x", "y", "w", "h", "o", "p"] as const) b[p] += (t[p] - b[p]) * lag;
        b.c = b.c.map((v, j) => v + (t.c[j] - v) * lag) as Rgb;
        if (b.o < 0.01 || b.h < 1) return;
        const wave = still ? 0 : Math.sin(s.age / 190 + i * 1.3) * Math.sin(s.age / 430 + i * 0.7);
        const h = Math.max(b.w, b.h * (1 + wave * b.p));
        cx.save();
        cx.globalAlpha = Math.min(1, b.o);
        cx.fillStyle = css(b.c);
        cx.translate(b.x, b.y + (BASED.includes(kind) ? (b.h - h) / 2 : 0));
        cx.rotate(b.r);
        cx.beginPath();
        cx.roundRect(-b.w / 2, -h / 2, b.w, h, b.w / 2);
        cx.fill();
        cx.restore();
      });
      labels(kind, s.age, W, H);
      if (kind === "race") race(s.age);
      if (kind === "total") count.current!.textContent = nf(Math.round((year.total / 60) * (still ? 1 : 1 - (1 - Math.min(1, s.age / 1900)) ** 4)));
      const all = LOOK[kind][2], f = all ? Math.min(1, s.age / all) : 1;
      [...prog.current!.children].forEach((x, i) => (x as HTMLElement).style.setProperty("--p", `${i < s.at ? 1 : i > s.at ? 0 : f}`));
      if (all && f >= 1 && !still && !s.paused) next.current(s.at + 1);
    };
    frame = requestAnimationFrame(draw);
    return () => cancelAnimationFrame(frame);
  }, [year, kinds]);

  const keys = (e: React.KeyboardEvent) => {
    e.stopPropagation();
    if (e.key === "ArrowRight") go(at + 1);
    else if (e.key === "ArrowLeft") go(at - 1);
    else if (e.code === "Space") {
      e.preventDefault();
      if (!e.repeat) pause(!paused);
    } else if (e.key === "F5" || (e.ctrlKey && e.key.toLowerCase() === "r")) e.preventDefault(); // recarregaria a página
  };
  const save = async () => {
    const blob = await new Promise<Blob | null>((ok) => box.current!.querySelector<HTMLCanvasElement>(".card")!.toBlob(ok));
    if (!blob) return;
    const data = [...new Uint8Array(await blob.arrayBuffer())];
    try {
      const name = await invoke<string | null>("save_image", { name: `Retrospectiva ${year.y}.png`, data });
      if (name) setSaved(`Salva como “${name}”.`);
    } catch (e) {
      setSaved(capital(e));
    }
  };

  const night = Math.round(year.night * 100);
  const screens: Record<Kind, () => ReactNode> = {
    intro: () => <div className="half"><p>Sua retrospectiva</p><div className="big">{year.y}</div><p>Tudo o que você ouviu, contado pelas barras do Gambify.</p></div>,
    total: () => <div className="half"><p>Você deu play e deixou tocar por</p><div className="big count" ref={count}>0</div>
      <p>minutos. {year.total >= 86400 && `São ${nf(year.total / 86400, 1)} dias inteiros de música. `}{cap(MONTHS[year.peak])} foi o mês mais barulhento.</p></div>,
    clock: () => <div className="half"><p>Seu relógio musical marca</p><div className="big">{year.hour}h</div>
      <p>{night}% do que você ouviu tocou entre 21h e 5h.{night >= 30 && " Os vizinhos agradecem o fone."}</p></div>,
    quiz: () => <><p>Antes de contar, um palpite:</p><div className="big name ask">Quem foi o seu artista do ano?</div>
      <div className="quiz">{options.map((o) => (
        <button key={o.key} disabled={!!answer} data-look={answer ? (o.key === first.key ? "yes" : "no") : undefined} onClick={() => setAnswer(o.key)}>{o.name}</button>
      ))}</div></>,
    artist: () => <div className="half"><p>{answer ? (answer === first.key ? "Acertou! " : "Quase! ") : ""}Seu artista do ano</p><Name text={first.name} />
      <p>{nf(Math.round(first.secs / 60))} minutos juntos. {cap(MONTHS[best])} foi o auge: {time(first.months[best])} em um mês só.</p></div>,
    race: () => <><p>A disputa pelo topo, mês a mês</p>
      <div className="race" ref={raceBox}>{year.artists.map((a, i) => <div key={a.key} style={{ background: colors[i] }}><span>{a.name}</span><em /></div>)}</div>
      <div className="when" ref={when} aria-hidden /></>,
    song: () => <div className="half"><p>A música do seu ano</p><Name text={song.title} />
      <p>{song.artist}. Tocou {times(song.count)}. A primeira foi em {day(year.first)}. Cada barra é uma semana.</p></div>,
    top: () => <><p>As que mais tocaram</p>
      <ol className="top5">{year.songs.slice(0, 5).map((s, i) => <li key={s.key}>{i + 1}<Art track={s.track} /><span>{s.title}</span><small>{times(s.count)}</small></li>)}</ol></>,
    back: () => <div className="half"><p>Você tinha esquecido dela</p><Name text={year.back!.song.title} />
      <p>Ficou {Math.round(year.back!.days)} dias sem tocar. Voltou em {day(year.back!.at)}{year.back!.after > 0 && ` e já tocou mais ${times(year.back!.after)}`}.</p></div>,
    end: () => <><Card year={year} /><div className="half"><div className="big">É isso.</div><p>Seu ano em uma imagem, para guardar ou mandar para alguém.</p>
      <div className="acts"><button className="go-on" onClick={() => void save()}>Salvar imagem</button><button className="retry" onClick={() => go(0)}>Ver de novo</button></div>
      <p className="told" aria-live="polite">{saved}</p></div></>,
  };
  const [back, ink] = LOOK[kind];
  return (
    <dialog ref={box} className="retro" tabIndex={-1} aria-label={`Retrospectiva ${year.y}`} style={{ "--b": back, "--i": ink } as CSSProperties}
      onKeyDown={keys} onCancel={(e) => (e.preventDefault(), close())} onClose={close}>
      <canvas ref={canvas} className="bars" aria-hidden />
      <div className="prog" ref={prog} aria-hidden>{kinds.map((k) => <i key={k} />)}</div>
      {music && <div className="on-air"><AudioLines size={18} />{music.title}</div>}
      {at > 0 && <button className="hit l" tabIndex={-1} aria-label="Tela anterior" onClick={() => go(at - 1)} />}
      {at < kinds.length - 1 && <button className="hit r" tabIndex={-1} aria-label="Próxima tela" onClick={() => go(at + 1)} />}
      {kinds.map((k, i) => <section key={k} className={`sc sc-${k}`} data-on={i === at || undefined} inert={i !== at}>{screens[k]()}</section>)}
      <div className="tools">
        <button className="icon" aria-label={paused ? "Continuar" : "Pausar"} onClick={() => pause(!paused)}>{paused ? <Play size={20} fill="currentColor" /> : <Pause size={20} fill="currentColor" />}</button>
        <button className="icon" aria-label="Fechar" onClick={close}><X size={20} /></button>
      </div>
    </dialog>
  );
}

/** Nome em letras grandes; os compridos, menores. */
const Name = ({ text }: { text: string }) => <div className="big name" data-long={text.length > 24 || undefined}>{text}</div>;

// ---------------------------------------------------------------- imagem para guardar
function Card({ year }: { year: Year }) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const g = ref.current!.getContext("2d")!;
    const [back, text, soft] = ["#18181b", "#f5f5f5", "#a6a6ad"];
    const show = (s: number) => (g.font = `700 ${s}px Bahnschrift, "Segoe UI", sans-serif`);
    const small = (s: number) => (g.font = `600 ${s}px "Segoe UI", sans-serif`);
    const put = (t: string, x: number, y: number, c: string) => ((g.fillStyle = c), g.fillText(t, x, y));
    g.fillStyle = back;
    g.fillRect(0, 0, 1080, 1920);
    const most = Math.max(...year.months);
    year.months.forEach((v, i) => {
      const h = Math.max(56, (430 * v) / most), x = 80 + i * 78.7;
      g.fillStyle = RAIN[i];
      g.beginPath();
      g.roundRect(x, 540 - h, 56, h, 28);
      g.fill();
      small(26);
      g.textAlign = "center";
      put(MONTHS[i][0].toUpperCase(), x + 28, 586, soft);
    });
    g.textAlign = "left";
    show(250);
    put(String(year.y), 66, 830, text);
    g.textAlign = "right";
    show(92);
    put(nf(Math.round(year.total / 60)), 1000, 775, text);
    small(34);
    put("minutos de música", 1000, 826, soft);
    g.textAlign = "left";
    const lists: [string, string[], number, number][] = [["Artistas", year.artists.map((a) => a.name), 80, 330], ["Músicas", year.songs.slice(0, 5).map((s) => s.title), 490, 460]];
    let size = 56;
    show(size);
    while (size > 40 && lists.some(([, l, , w]) => l.some((t) => g.measureText(t).width > w))) show(--size);
    for (const [name, list, x, w] of lists) {
      small(34);
      put(name, x, 960, soft);
      show(size);
      list.forEach((t, i) => {
        while (g.measureText(t).width > w) t = `${[...t.replace(/…$/, "")].slice(0, -1).join("")}…`;
        put(String(i + 1), x, 1050 + i * 88, soft);
        put(t, x + 50, 1050 + i * 88, text);
      });
    }
    g.globalAlpha = 0.35;
    g.fillStyle = soft;
    g.fillRect(80, 1500, 920, 3);
    g.globalAlpha = 1;
    small(34);
    put("Minha hora", 80, 1580, soft);
    put("Mês mais musical", 490, 1580, soft);
    show(76);
    put(`${year.hour}h`, 80, 1662, text);
    put(cap(MONTHS[year.peak]), 490, 1662, text);
    [10, 18, 26, 18, 10].forEach((h, i) => {
      g.fillStyle = RAIN[i * 2];
      g.beginPath();
      g.roundRect(80 + i * 16, 1812 - h, 9, h * 2, 4.5);
      g.fill();
    });
    show(60);
    put("Gambify", 178, 1833, text);
  }, [year]);
  return <canvas ref={ref} className="card" width={1080} height={1920} role="img" aria-label={`Resumo de ${year.y}: ${nf(Math.round(year.total / 60))} minutos de música`} />;
}
