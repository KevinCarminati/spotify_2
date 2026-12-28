import { invoke } from "@tauri-apps/api/core";
import { useEffect, useRef, useState } from "react";
import { Line } from "./Settings";
import { Slider } from "./Slider";
import { attempt, prefs, useValue, type Sound } from "./store";

// Os mesmos ajustes e faixas do celular (celular/lib/core/equalizer.dart); as faixas também estão em equalizer.rs.
export const FREQS = ["60 Hz", "250 Hz", "1 kHz", "3 kHz", "10 kHz"];
const PRESETS: [string, number[]][] = [
  ["Normal", [0, 0, 0, 0, 0]], ["Mais grave", [5, -1.5, 0, 0, 0]], ["Mais agudo", [0, 0, 0, 1, 3.5]],
  ["Voz em destaque", [-1.5, -2, 0, 2.5, 1]], ["Grave e agudo", [4, -1.5, 0, 0, 3]], ["Noite", [-4, -1, 0, 1, 0]],
];
const LIMIT = 12;
const LONGEST = 12; // segundos de transição

/** Muda o som na hora. `keep`: false enquanto arrasta; só o fim é gravado. */
function change(next: Partial<Sound>, keep = true) {
  const sound = { ...prefs.get().sound, ...next };
  prefs.set({ ...prefs.get(), sound });
  void attempt(invoke("set_sound", { sound, keep }));
}

/** Como uma música passa para a próxima. */
const CHANGES: [string, Partial<Sound>, string][] = [
  ["Desligada", { fade: false, cut: false }, "Uma música começa assim que a outra acaba."],
  ["No tempo certo", { fade: false, cut: true }, "A música toca até o fim, o silêncio é pulado e a próxima entra na batida."],
  ["Com mistura", { fade: true, cut: false }, "O fim de uma música se mistura com o começo da próxima."],
];

export function FadeSetting() {
  const { fade, cut, secs } = useValue(prefs).sound;
  const [drag, setDrag] = useState<number | null>(null);
  const of = (v: number) => 1 + Math.round(v * (LONGEST - 1));
  const shown = drag ?? secs;
  const now = CHANGES[fade ? 2 : cut ? 1 : 0];
  return <>
    <Line title="Transição entre as músicas" note={now[2] + (fade || cut ? " As que seguem a ordem do mesmo álbum continuam emendadas." : "")}>
      <div className="choice" role="group" aria-label="Transição entre as músicas">
        {CHANGES.map((c) => <button key={c[0]} aria-pressed={c === now} onClick={() => change(c[1])}>{c[0]}</button>)}
      </div>
    </Line>
    {fade && (
      <div className="setting below">
        <div className="seconds">
          <Slider label="Duração da transição" text={`${shown} segundos`} value={(shown - 1) / (LONGEST - 1)} step={1 / (LONGEST - 1)}
            onDrag={(v) => setDrag(v === null ? null : of(v))} onChange={(v) => change({ secs: of(v) })} />
          <b>{shown} s</b>
        </div>
      </div>
    )}
  </>;
}

/** Quanto o ajuste muda cada frequência. */
function Curve({ bands }: { bands: number[] }) {
  const [points, setPoints] = useState<number[]>([]);
  const key = bands.join();
  useEffect(() => {
    let live = true;
    invoke<number[]>("equalizer_curve", { bands }).then((p) => live && setPoints(p), () => {});
    return () => void (live = false);
  }, [key]);
  const y = (db: number) => 75 - (Math.max(-LIMIT, Math.min(LIMIT, db)) / LIMIT) * 70;
  return (
    <svg viewBox="0 0 600 150" preserveAspectRatio="none" aria-hidden>
      <line x1="0" x2="600" y1="75" y2="75" />
      <polyline points={points.map((db, i) => `${(i / (points.length - 1)) * 600},${y(db).toFixed(1)}`).join(" ")} />
    </svg>
  );
}

const signed = (n: number) => (n > 0 ? "+" : "") + n.toLocaleString("pt-BR").replace("-", "−");

/** Um ajuste pronto guardado por uma versão antiga, com outros valores: passa a valer o de agora. */
export function updatePreset() {
  const { preset, bands } = prefs.get().sound;
  const now = PRESETS.find(([name]) => name === preset)?.[1];
  if (now && now.join() !== bands.join()) change({ bands: now });
}

export function EqualizerSetting() {
  const { eq, preset, bands, mine } = useValue(prefs).sound;
  const dirty = useRef(false);
  /** mexer numa faixa liga o equalizador: senão, nada mudaria no som */
  const move = (i: number, v: number, keep: boolean) => {
    const next = bands.map((b, k) => (k === i ? v : b));
    dirty.current = !keep;
    change({ eq: true, preset: "", bands: next, mine: next }, keep);
  };
  const done = () => dirty.current && ((dirty.current = false), change({}));
  const all = mine ? [...PRESETS, ["", mine] as [string, number[]]] : PRESETS;
  return <>
    <Line title="Equalizador" note={eq ? "Muda os graves e os agudos na hora de tocar. Os arquivos continuam iguais." : "O som sai como foi gravado."}>
      <button className="switch" role="switch" aria-checked={eq} aria-label="Equalizador" onClick={() => change({ eq: !eq })} />
    </Line>
    <div className="setting below">
      <div className="equal" data-off={eq ? undefined : ""}>
        <div className="presets" role="group" aria-label="Ajustes prontos">
          {all.map(([name, values]) => (
            <button key={name} aria-pressed={name === preset} onClick={() => change({ eq: true, preset: name, bands: values })}>{name || "Do meu jeito"}</button>
          ))}
        </div>
        <div className="bands">
          <Curve bands={bands} />
          {FREQS.map((name, i) => (
            <label key={name} className="band">
              <b>{signed(bands[i])}</b>
              <input type="range" min={-LIMIT} max={LIMIT} step={0.5} value={bands[i]} aria-label={name} aria-valuetext={`${signed(bands[i])} dB`}
                onChange={(e) => move(i, Number(e.target.value), false)} onPointerUp={done} onKeyUp={done} onBlur={done} onDoubleClick={() => move(i, 0, true)} />
              <small>{name}</small>
            </label>
          ))}
        </div>
        <p className="note">Dois cliques numa faixa voltam para o zero.</p>
      </div>
    </div>
  </>;
}
