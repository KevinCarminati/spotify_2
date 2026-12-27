import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { ClipboardList, Download, Ellipsis, Keyboard, Pause, Play, Timer, Undo2, X } from "lucide-react";
import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { Art } from "./Art";
import type { Item } from "./Menu";
import { PasteTranslation } from "./PasteTranslation";
import { Slider } from "./Slider";
import {
  ask, attempt, capital, editing, everyTick, fmt, library, menu, notify, position, prefs, send, state, useValue,
} from "./store";

type Row = { t: number | null; text: string; blank: boolean };
export type Translation = { tr: string[]; check: boolean[]; extra: string[] };
type Doc = {
  rows: Row[]; offset: number; headers: [string, string][];
  trans: Record<string, Translation>; notes: Record<string, string>;
};
type Step = 1 | 2 | 3;

const LANGS: [string, string][] = [
  ["pt", "Português"], ["en", "Inglês"], ["es", "Espanhol"], ["fr", "Francês"],
  ["it", "Italiano"], ["de", "Alemão"], ["ja", "Japonês"], ["ko", "Coreano"],
];
const SHORTCUTS = `Espaço ou Enter: marca a frase e vai para a próxima
Backspace: desfaz
↑ ↓: escolhe a frase
− e +: 0,1 s antes ou depois
Delete: apaga o tempo ou a tradução
F2 ou duplo clique: edita o texto da frase
← →: volta ou avança 5 s
P: toca ou pausa
Ctrl+Z: desfaz (tempos e tradução)
Ctrl+S: salva`;
const LEAD = 1.5; // ao começar a marcar, toca um pouco antes da última frase marcada

/** 74.3 → "1:14,30" */
const stamp = (t: number) => {
  const cs = Math.round(t * 100);
  return `${Math.floor(cs / 6000)}:${String(Math.floor(cs / 100) % 60).padStart(2, "0")},${String(cs % 100).padStart(2, "0")}`;
};
/** "1:14,3", "14.3" ou "14" → segundos; undefined se não fizer sentido */
export function parseTime(s: string) {
  const m = s.trim().match(/^(?:(\d{1,3}):)?(\d{1,3})(?:[.,](\d{1,3}))?$/);
  if (!m || (m[1] && Number(m[2]) > 59)) return undefined;
  return Math.round((Number(m[1] ?? 0) * 60 + Number(m[2]) + Number(`0.${m[3] ?? 0}`)) * 100) / 100;
}
const plainText = (rows: Row[]) =>
  rows.map((r, i) => (r.blank && i ? "\n" : "") + (r.text || "♪")).join("\n");
const hasText = (s: string) => !["", "♪"].includes(s.trim());
/** para achar frases iguais: sem maiúsculas, acentos nem pontuação */
const simple = (s: string) =>
  s.toLowerCase().normalize("NFKD").replace(/\p{M}|[’']/gu, "").replace(/[^\p{L}\p{N}]+/gu, " ").trim();
const empty = (n: number): Translation => ({ tr: Array(n).fill(""), check: Array(n).fill(false), extra: [] });

/** Frase tocando agora (-1 = nenhuma), agendada para a hora exata da próxima. */
function useNow(rows: Row[], offset: number, active: boolean) {
  const s = useValue(state);
  const [now, setNow] = useState(-1);
  useEffect(() => {
    if (!active) return setNow(-1);
    let timer = 0;
    const update = () => {
      const p = position() + offset + 0.02;
      let best = -1;
      let next = Infinity;
      rows.forEach((r, i) => {
        if (r.t === null) return;
        if (r.t > p) next = Math.min(next, r.t);
        else if (best < 0 || r.t >= rows[best].t!) best = i;
      });
      setNow(best);
      if (s.playing && next < Infinity) timer = window.setTimeout(update, Math.max(20, Math.min(60_000, (next - p + 0.02) * 1000)));
    };
    update();
    return () => clearTimeout(timer);
  }, [rows, offset, active, s]);
  return now;
}

export function Editor({ id }: { id: string }) {
  const [doc, setDoc] = useState<Doc | null>(null);
  const [failed, setFailed] = useState("");
  useEffect(() => {
    send({ cmd: "hold", on: true });
    invoke<Doc>("editor_open", { id }).then(setDoc, (e) => setFailed(capital(e)));
    return () => {
      send({ cmd: "hold", on: false });
      void invoke("editor_dirty", { dirty: false });
    };
  }, [id]);
  if (failed)
    return (
      <section className="panel editor"><div className="no-lyrics"><p>{failed}</p>
        <div className="actions"><button className="solid" onClick={() => editing.set(null)}>Fechar</button></div></div></section>
    );
  return doc && <Desk id={id} first={doc} />;
}

function Desk({ id, first }: { id: string; first: Doc }) {
  const track = useValue(library).tracks.get(id);
  const s = useValue(state);
  const here = s.id === id;
  const playing = here && s.playing;

  const [doc, setDoc] = useState(first);
  const [step, setStep] = useState<Step>(first.rows.some((r) => r.t !== null) ? 2 : 1);
  const [text, setText] = useState(() => plainText(first.rows));
  const [typed, setTyped] = useState(false); // o texto do passo 1 ainda não foi para `doc`
  const [at, setAt] = useState(() => Math.max(0, first.rows.findIndex((r) => r.t === null)));
  const [lang, setLang] = useState(() => prefs.get().translation || Object.keys(first.trans)[0] || "pt");
  const [changed, setChanged] = useState<{ original: boolean; langs: string[] }>({ original: false, langs: [] });
  const [field, setField] = useState<"time" | "text" | "tr" | null>(null);
  const [error, setError] = useState("");
  const [shifting, setShifting] = useState(false);
  const [pasting, setPasting] = useState(false);
  const undos = useRef<{ rows: Row[]; trans: Doc["trans"]; at: number; step: Step }[]>([]);
  const list = useRef<HTMLDivElement>(null);

  const rows = doc.rows;
  const tr = doc.trans[lang] ?? empty(rows.length);
  const now = useNow(rows, doc.offset, here && step > 1);
  const dirty = typed || changed.original || changed.langs.length > 0;
  useEffect(() => void invoke("editor_dirty", { dirty }), [dirty]);
  useLayoutEffect(() => {
    list.current?.querySelector(`[data-row="${at}"]`)?.scrollIntoView({ block: "nearest" });
  }, [at, step]);

  // ------------------------------------------------------------- mudanças
  const remember = () => {
    undos.current.push({ rows, trans: doc.trans, at, step });
    if (undos.current.length > 200) undos.current.shift();
  };
  const setRows = (next: Row[]) => {
    remember();
    setDoc({ ...doc, rows: next });
    setChanged({ ...changed, original: true });
  };
  const setRow = (i: number, part: Partial<Row>) => setRows(rows.map((r, k) => (k === i ? { ...r, ...part } : r)));
  const setTime = (i: number, t: number | null) => setRow(i, { t: t === null ? null : Math.max(0, Math.round(t * 100) / 100) });
  const setTr = (next: Translation) => {
    remember();
    setDoc({ ...doc, trans: { ...doc.trans, [lang]: next } });
    setChanged({ ...changed, langs: [...new Set([...changed.langs, lang])] });
  };
  const undo = () => {
    const u = undos.current.pop();
    if (!u) return notify("Nada para desfazer.");
    setDoc({ ...doc, rows: u.rows, trans: u.trans });
    setAt(u.at);
    setField(null);
    if (u.step !== step) setStep(u.step);
  };
  /** Leva o texto do passo 1 para as frases (tempos e traduções acompanham). */
  const settle = async (): Promise<Doc> => {
    if (!typed) return doc;
    const next = await invoke<Doc>("editor_text", { doc, text });
    undos.current = [];
    setDoc(next);
    setText(plainText(next.rows));
    setTyped(false);
    setChanged((c) => ({ ...c, original: true }));
    return next;
  };
  const go = async (to: Step) => {
    if (to === step) return;
    const d = await attempt(settle());
    if (!d) return;
    if (to === 1) setText(plainText(d.rows));
    if (to === 2) setAt(Math.max(0, d.rows.findIndex((r) => r.t === null)));
    if (to === 3) setAt(Math.max(0, d.rows.findIndex((r, i) => hasText(r.text) && !d.trans[lang]?.tr[i])));
    setField(null);
    setError("");
    setStep(to);
  };

  // ------------------------------------------------------------- tocar
  const play = (pos: number) => send({ cmd: "listen", id, pos: Math.max(0, pos) });
  const toggle = () => (here ? send({ cmd: "toggle" }) : play(0));
  const skip = (d: number) => here && send({ cmd: "seek", pos: Math.max(0, position() + d) });
  const lastBefore = (i: number) => rows.slice(0, i).reduce<number | null>((t, r) => r.t ?? t, null);
  const hear = (i: number) => {
    const t = rows[i]?.t ?? lastBefore(i);
    if (t === null) return notify("Esta frase ainda não tem tempo.");
    play(t - doc.offset);
  };
  const mark = () => {
    if (!rows.length) return;
    if (!here || (!s.playing && s.pos === 0)) {
      const t = lastBefore(at);
      return play(t === null ? 0 : t - doc.offset - LEAD);
    }
    if (!s.playing) return send({ cmd: "toggle" });
    setTime(at, position());
    if (at < rows.length - 1) setAt(at + 1);
    else notify("Última frase marcada. Ouça para conferir e salve.");
  };
  const nudge = (d: number) => {
    const t = rows[at]?.t;
    if (t != null) setTime(at, t + d);
  };

  // ------------------------------------------------------------- tradução
  const slots = rows.flatMap((r, i) => (hasText(r.text) ? [i] : []));
  const place = (values: string[], checks: boolean[], extra: string[], from: number[]) => {
    const next = { tr: [...tr.tr], check: [...tr.check], extra };
    from.forEach((i, k) => ((next.tr[i] = values[k] ?? ""), (next.check[i] = checks[k] ?? false)));
    setTr(next);
  };
  const below = () => slots.filter((i) => i >= at);
  const push = () => {
    if (!slots.includes(at)) return;
    const b = below();
    const over = tr.tr[b[b.length - 1]];
    place(["", ...b.map((i) => tr.tr[i])], [false, ...b.map((i) => tr.check[i])], over || tr.extra.length ? [over, ...tr.extra] : [], b);
  };
  const pull = () => {
    if (!slots.includes(at)) return;
    const b = below();
    place([...b.slice(1).map((i) => tr.tr[i]), tr.extra[0] ?? ""], b.slice(1).map((i) => tr.check[i]), tr.extra.slice(1), b);
  };
  const joinNext = () => {
    if (!slots.includes(at)) return;
    const b = below();
    const values = [...b.map((i) => tr.tr[i]), ...tr.extra.slice(0, 1)];
    if (values.length < 2) return notify("Não há tradução embaixo para juntar.");
    const [a, c, ...rest] = values;
    place([[a, c].filter(Boolean).join(" "), ...rest], [false, ...b.slice(2).map((i) => tr.check[i])], tr.extra.slice(1), b);
  };
  const putTr = (i: number, value: string) => {
    const v = value.split(/\s+/).filter(Boolean).join(" ");
    if (v === tr.tr[i] && !tr.check[i]) return;
    const next = { ...tr, tr: [...tr.tr], check: [...tr.check] };
    next.tr[i] = v;
    next.check[i] = false;
    const key = simple(rows[i].text);
    if (v && key) rows.forEach((r, k) => { if (!next.tr[k] && simple(r.text) === key) next.tr[k] = v; }); // refrão repetido
    setTr(next);
  };
  const clearTr = () => (tr.tr[at] || tr.check[at]) && place([""], [false], tr.extra, [at]);

  // ------------------------------------------------------------- salvar e fechar
  const confirm = (title: string, message: string, action: string) =>
    new Promise<boolean>((ok) => {
      let yes = false;
      ask.set({ title, text: message, value: "", action, done: () => void (yes = true) });
      const stop = ask.subscribe(() => { if (!ask.get()) { stop(); ok(yes); } });
    });
  const save = async (): Promise<boolean> => {
    const d = await attempt(settle());
    if (!d) return false;
    const original = typed || changed.original;
    if (!original && !changed.langs.length) return notify("Nenhuma alteração para salvar."), true;
    const none = d.rows.flatMap((r, i) => (r.t === null ? [i + 1] : []));
    if (original && none.length && none.length < d.rows.length) {
      const which = none.slice(0, 8).join(", ") + (none.length > 8 ? "…" : "");
      if (!(await confirm("Faltam tempos", `${none.length === 1 ? "Uma frase ainda está sem tempo" : `${none.length} frases ainda estão sem tempo`} (${which}). Se salvar assim, ${none.length === 1 ? "ela fica" : "elas ficam"} de fora da letra.`, "Salvar assim mesmo")))
        return false;
    }
    const done = await attempt(invoke("editor_save", { id, doc: d, original, changed: changed.langs }).then(() => true));
    if (!done) return false;
    setChanged({ original: false, langs: [] });
    setDoc({ ...d, notes: {} });
    notify("Letra salva.");
    return true;
  };
  const close = (then: () => void) => {
    if (!dirty) return then();
    ask.set({
      title: "Salvar as alterações?", text: "A letra foi mudada e ainda não foi salva.", value: "", action: "Salvar",
      other: { label: "Não salvar", run: then },
      done: () => void setTimeout(() => void live.current.save().then((ok) => ok && then())), // depois de esta pergunta fechar
    });
  };
  const leave = () => close(() => editing.set(null));
  const exportFile = async () => {
    const d = await attempt(settle());
    const name = d && (await attempt(invoke<string | null>("editor_export", { id, doc: d })));
    if (name) notify(`Letra exportada: “${name}”.`);
  };

  // ------------------------------------------------------------- teclado
  const keys = (e: KeyboardEvent) => {
    if (ask.get() || menu.get() || pasting) return;
    const k = e.key;
    if (e.ctrlKey && k.toLowerCase() === "s") return e.preventDefault(), void save();
    if (k === "F5" || (e.ctrlKey && k.toLowerCase() === "r")) return e.preventDefault(); // recarregaria a página
    if ((e.target as HTMLElement).matches("input, textarea, [role=slider]")) return;
    const button = !!(e.target as HTMLElement).closest("button");
    const act =
      e.ctrlKey ? (k.toLowerCase() === "z" && step > 1 ? undo : null)
      : k.toLowerCase() === "p" ? toggle
      : k === " " && step !== 2 ? toggle
      : step === 1 ? null
      : k === "ArrowDown" ? () => setAt(Math.min(rows.length - 1, at + 1))
      : k === "ArrowUp" ? () => setAt(Math.max(0, at - 1))
      : k === "ArrowLeft" ? () => skip(-5)
      : k === "ArrowRight" ? () => skip(5)
      : k === "F2" ? () => setField(step === 2 ? "text" : slots.includes(at) ? "tr" : null)
      : step === 3 ? (k === "Delete" ? clearTr : k === "Enter" && !button ? () => slots.includes(at) && setField("tr") : null)
      : k === " " || (k === "Enter" && !button) ? (e.repeat ? () => {} : mark)
      : k === "Backspace" ? undo
      : k === "Delete" ? () => rows[at]?.t !== null && setTime(at, null)
      : k === "-" ? () => nudge(-0.1)
      : k === "+" || k === "=" ? () => nudge(0.1)
      : null;
    if (!act) return;
    e.preventDefault();
    act();
  };
  const live = useRef({ keys, close, save });
  live.current = { keys, close, save };
  useEffect(() => {
    const down = (e: KeyboardEvent) => live.current.keys(e);
    addEventListener("keydown", down);
    const stop = listen("closing", () => live.current.close(() => void invoke("quit")));
    return () => {
      removeEventListener("keydown", down);
      void stop.then((f) => f());
    };
  }, []);

  // ------------------------------------------------------------- tela
  const under = (items: Item[]) => (e: React.MouseEvent) => {
    const r = e.currentTarget.getBoundingClientRect();
    menu.set({ x: r.left, y: r.bottom + 4, items });
  };
  const more: Item[] = [
    { label: "Exportar .lrc…", icon: Download, run: () => void exportFile() },
    { label: "Adiantar ou atrasar a letra inteira", icon: Timer, off: !rows.some((r) => r.t !== null), run: () => void go(2).then(() => setShifting(true)) },
    { label: "Atalhos do teclado", icon: Keyboard, run: () => ask.set({ title: "Atalhos do teclado", text: SHORTCUTS, value: "", action: "Entendi", done: () => {} }) },
  ];
  const count = (n: number, of: number, what: string) => <span className="count" data-all={of > 0 && n === of ? "" : undefined}><b>{n} de {of}</b> {what}</span>;
  let top = -1; // maior tempo até aqui, para achar os que saíram da ordem
  const late = rows.map((r) => {
    const bad = r.t !== null && r.t < top;
    if (r.t !== null) top = Math.max(top, r.t);
    return bad;
  });
  const written = text.split("\n").filter((l) => l.trim()).length;
  const shift = -doc.offset;
  const setShift = (v: number) => {
    setDoc({ ...doc, offset: Math.round(-v * 10) / 10 || 0 });
    setChanged({ ...changed, original: true });
  };
  const shiftText = `${shift > 0 ? "+" : shift < 0 ? "−" : ""}${Math.abs(shift).toFixed(1).replace(".", ",")} s`;
  const commitTime = (v: string, i: number) => {
    const old = rows[i].t;
    if (v.trim() === (old === null ? "" : stamp(old))) return setField(null), true;
    const t = parseTime(v);
    if (t === undefined) return setError("Digite o tempo assim: 0:14,3"), false;
    setField(null);
    setError("");
    setTime(i, t);
    return true;
  };

  return (
    <>
      <section className="panel editor" aria-label="Editor de letra">
        <header>
          <div className="editor-song"><Art track={track} /><div className="names"><strong>{track?.title}</strong><span>{track?.artist}</span></div></div>
          <div className="steps">
            {(["Letra", "Tempos", "Tradução"] as const).map((name, i) => (
              <button key={name} aria-pressed={step === i + 1} onClick={() => void go((i + 1) as Step)}><b>{i + 1}</b>{name}</button>
            ))}
          </div>
          <div className="editor-end">
            <button className="icon" title="Mais opções" aria-haspopup onClick={under(more)}><Ellipsis size={20} /></button>
            <button className="text" onClick={leave}>Fechar</button>
            <button className="solid" onClick={() => void save()}>Salvar</button>
          </div>
        </header>

        {step === 1 ? (
          <textarea value={text} autoFocus spellCheck={false} aria-label="Letra, uma frase por linha"
            placeholder={"Escreva ou cole a letra aqui, uma frase por linha.\nDeixe uma linha em branco entre as estrofes e use ♪ nos trechos sem voz."}
            onChange={(e) => (setText(e.target.value), setTyped(true))} />
        ) : !rows.length ? (
          <div className="no-lyrics"><p>Escreva a letra primeiro, no passo 1.</p></div>
        ) : (
          <div className="desk" ref={list} data-step={step} role="listbox" aria-label={step === 2 ? "Frases e tempos" : "Frases e tradução"}>
            {rows.map((r, i) => {
              const picked = i === at;
              const props = {
                className: "phrase", role: "option", "aria-selected": picked, "data-row": i,
                "data-now": i === now ? "" : undefined, "data-past": i < now ? "" : undefined, onClick: () => setAt(i),
              };
              if (step === 2)
                return (
                  <div key={i} {...props} onDoubleClick={() => setField("text")}>
                    {picked && field === "time" ? (
                      <Field label="Tempo da frase" value={r.t === null ? "" : stamp(r.t)} hint="0:00,00" small
                        onInput={() => setError("")} onDone={(v) => commitTime(v, i)} onCancel={() => (setField(null), setError(""))} />
                    ) : (
                      <button className="stamp" tabIndex={-1} data-late={late[i] || undefined}
                        title={late[i] ? "Este tempo vem antes do da frase anterior" : "Clique para digitar o tempo"}
                        onDoubleClick={(e) => e.stopPropagation()}
                        onClick={(e) => { e.stopPropagation(); setAt(i); setField("time"); }}>{r.t === null ? "—" : stamp(r.t)}</button>
                    )}
                    {picked && field === "text" ? (
                      <Field label="Texto da frase" value={r.text} onCancel={() => setField(null)}
                        onDone={(v) => { setField(null); const n = v.trim() === "♪" ? "" : v.trim(); if (n !== r.text) setRow(i, { text: n }); return true; }} />
                    ) : <span className="words">{r.text || "♪"}</span>}
                    {picked && !field && (
                      <span className="row-tools">
                        {r.t !== null && <>
                          <button tabIndex={-1} title="0,1 s antes (−)" onClick={() => nudge(-0.1)}>−0,1</button>
                          <button tabIndex={-1} title="0,1 s depois (+)" onClick={() => nudge(0.1)}>+0,1</button>
                          <button tabIndex={-1} title="Apagar o tempo (Delete)" onClick={() => setTime(i, null)}><X size={15} /></button>
                        </>}
                        <button tabIndex={-1} title="Ouvir desta frase" onClick={() => hear(i)}><Play size={14} fill="currentColor" /></button>
                      </span>
                    )}
                  </div>
                );
              const can = hasText(r.text);
              return (
                <div key={i} {...props} onDoubleClick={() => can && setField("tr")}
                  onContextMenu={(e) => {
                    setAt(i);
                    const go = (run: () => void) => () => setTimeout(run); // com a frase clicada já escolhida
                    menu.set({ x: e.clientX, y: e.clientY, items: [
                      { label: "Ouvir desta frase", icon: Play, run: () => hear(i) },
                      { label: "Editar a tradução", off: !can, run: () => setField("tr") },
                      "---",
                      { label: "Juntar com a de baixo", off: !can, run: go(() => actions.current.joinNext()) },
                      { label: "Apagar a tradução", off: !tr.tr[i], danger: true, run: go(() => actions.current.clearTr()) },
                    ] });
                  }}>
                  <span className="words">{r.text || "♪"}</span>
                  {picked && field === "tr" ? (
                    <Field label="Tradução da frase" value={tr.tr[i] ?? ""} onCancel={() => setField(null)}
                      onDone={(v) => (setField(null), putTr(i, v), true)} />
                  ) : <span className="tr" data-none={!tr.tr[i] || undefined}>{tr.tr[i] || (can ? "sem tradução" : "")}</span>}
                  <span className="check">{tr.check[i] && "conferir"}</span>
                </div>
              );
            })}
            {step === 3 && tr.extra.map((x, k) => (
              <div key={`x${k}`} className="phrase extra">
                <span className="words">sobrou do texto colado</span><span className="tr">{x}</span>
                <span className="check"><button title="Descartar esta linha" onClick={() => setTr({ ...tr, extra: tr.extra.filter((_, j) => j !== k) })}><X size={15} /></button></span>
              </div>
            ))}
          </div>
        )}

        {step === 3 && doc.notes[lang] && <p className="editor-note">{doc.notes[lang]}</p>}
        {step === 2 && shifting && (
          <div className="shift">
            <span>A letra inteira aparece cedo ou tarde demais? Mude todas as frases juntas.</span>
            <button className="text" onClick={() => setShift(shift - 0.1)}>Mostrar antes</button>
            <b>{shiftText}</b>
            <button className="text" onClick={() => setShift(shift + 0.1)}>Mostrar depois</button>
            <button className="text" onClick={() => setShift(0)}>Zerar</button>
            <button className="icon" title="Fechar" onClick={() => setShifting(false)}><X size={17} /></button>
          </div>
        )}
        <footer>
          {step === 1 && <>
            <p>Uma frase por linha. Os tempos já marcados são mantidos.</p>
            <span>{written} {written === 1 ? "frase" : "frases"}</span>
            <button className="solid" disabled={!text.trim()} onClick={() => void go(2)}>Marcar os tempos</button>
          </>}
          {step === 2 && <>
            {count(rows.filter((r) => r.t !== null).length, rows.length, "marcadas")}
            <span className="error" role="status">{error}</span>
            <button className="text" title="Desfazer (Backspace)" onClick={undo}><Undo2 size={16} /> Desfazer</button>
            <button className="solid mark" disabled={!rows.length} onClick={mark}>
              {playing ? "Marcar esta frase" : here && s.pos > 0 ? "Continuar e marcar" : "Tocar e marcar"} <kbd>Espaço</kbd>
            </button>
          </>}
          {step === 3 && <>
            {count(slots.filter((i) => tr.tr[i]).length, slots.length, "traduzidas")}
            <button className="text" aria-haspopup title="Idioma da tradução" onClick={under(LANGS.map(([c, n]) => ({
              label: n, on: c === lang, run: () => setLang(c),
            })))}>{LANGS.find((l) => l[0] === lang)?.[1]}</button>
            <button className="text" title="Tira a tradução desta frase e sobe as de baixo" onClick={pull}>Puxar ↑</button>
            <button className="text" title="Deixa esta frase vazia e desce as traduções" onClick={push}>Empurrar ↓</button>
            <button className="solid" disabled={!slots.length} onClick={() => setPasting(true)}><ClipboardList size={16} /> Colar tradução</button>
          </>}
        </footer>
      </section>

      <footer className="player editor-player">
        <button className="play" title={playing ? "Pausar (P)" : "Tocar (P)"} onClick={toggle}>
          {playing ? <Pause size={20} fill="currentColor" /> : <Play size={20} fill="currentColor" className="nudge" />}
        </button>
        <button className="text" disabled={!here} title="Voltar 5 s (←)" onClick={() => skip(-5)}>−5 s</button>
        <Clock here={here} />
        <Slider label="Progresso" text={fmt(here ? position() : 0)} live={playing} step={0.01} disabled={!track?.duration}
          value={() => (here && s.duration > 0 ? position() / s.duration : 0)}
          onChange={(v) => (here ? send({ cmd: "seek", pos: v * s.duration }) : play(v * (track?.duration ?? 0)))} />
        <span className="time">{fmt(track?.duration ?? 0)}</span>
        <button className="text" disabled={!here} title="Avançar 5 s (→)" onClick={() => skip(5)}>+5 s</button>
      </footer>

      {pasting && (
        <PasteTranslation language={LANGS.find((l) => l[0] === lang)![1]} phrases={slots.length} replacing={tr.tr.some(Boolean)}
          onClose={() => setPasting(false)}
          onPaste={async (translation, original) => {
            const got = await invoke<Translation>("editor_paste", { texts: rows.map((r) => r.text), translation, original });
            setTr(got);
            setAt(Math.max(0, slots.find((i) => !got.tr[i] || got.check[i]) ?? 0));
            const check = got.check.filter(Boolean).length;
            notify(`${slots.filter((i) => got.tr[i]).length} de ${slots.length} frases traduzidas.` +
              (check ? ` ${check} para conferir.` : "") + (got.extra.length ? ` ${got.extra.length === 1 ? "Sobrou 1 linha" : `Sobraram ${got.extra.length} linhas`}, no fim da lista.` : ""));
          }} />
      )}
      <Actions into={actions} joinNext={joinNext} clearTr={clearTr} />
    </>
  );
}

// As ações do menu rodam depois que a frase clicada vira a escolhida: usam a versão mais recente.
const actions = { current: { joinNext: () => {}, clearTr: (): unknown => null } };
function Actions({ into, joinNext, clearTr }: { into: typeof actions; joinNext: () => void; clearTr: () => unknown }) {
  useLayoutEffect(() => void (into.current = { joinNext, clearTr }));
  return null;
}

/** Caixa de edição na própria linha: Enter ou sair confirma, Esc desiste. */
function Field({ label, value, hint, small, onInput, onDone, onCancel }: {
  label: string; value: string; hint?: string; small?: boolean; onInput?: () => void;
  onDone: (v: string) => boolean; onCancel: () => void;
}) {
  const ref = useRef<HTMLInputElement>(null);
  const over = useRef(false);
  useEffect(() => ref.current!.select(), []);
  const done = () => {
    if (!over.current) over.current = onDone(ref.current!.value);
  };
  return (
    <input ref={ref} autoFocus className={small ? "field small" : "field"} defaultValue={value} placeholder={hint} aria-label={label}
      spellCheck={false} onInput={onInput} onClick={(e) => e.stopPropagation()} onDoubleClick={(e) => e.stopPropagation()}
      onBlur={() => { done(); if (!over.current) { over.current = true; onCancel(); } }}
      onKeyDown={(e) => {
        if (e.key === "Enter") done();
        else if (e.key === "Escape") { over.current = true; onCancel(); } else return;
        e.preventDefault();
        e.stopPropagation();
      }} />
  );
}

function Clock({ here }: { here: boolean }) {
  const ref = useRef<HTMLSpanElement>(null);
  const s = useValue(state);
  useEffect(() => {
    const draw = () => {
      const p = here ? position() : 0;
      if (ref.current) ref.current.textContent = `${fmt(p)},${Math.floor((p % 1) * 10)}`;
    };
    draw();
    if (here && s.playing) return everyTick(draw);
  }, [s, here]);
  return <span className="time" ref={ref} />;
}
