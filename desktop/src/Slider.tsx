import { useEffect, useRef, useState, type KeyboardEvent, type PointerEvent, type WheelEvent } from "react";
import { everyTick } from "./store";

type Props = {
  label: string;
  text: string;
  /** valor de 0 a 1; função = lido 4 vezes por segundo enquanto `live` */
  value: number | (() => number);
  live?: boolean;
  step: number;
  disabled?: boolean;
  /** volume: balão com a porcentagem ao mudar, e a rodinha do mouse muda de `step` em `step` */
  percent?: boolean;
  onDrag?: (v: number | null) => void;
  onChange: (v: number) => void;
};

/** Para onde a rodinha leva um valor. null: ainda não girou o bastante. */
export function turn(e: WheelEvent, turned: { current: number }, value: number, step: number) {
  // um clique da rodinha vale 100; no touchpad, vêm muitos valores pequenos
  if (turned.current * e.deltaY < 0) turned.current = 0;
  turned.current += e.deltaMode ? Math.sign(e.deltaY) * 100 : e.deltaY;
  const clicks = Math.trunc(turned.current / 100);
  if (!clicks) return null;
  turned.current -= clicks * 100;
  // para no próximo múltiplo: de 24% vai para 25% ou 20%
  const now = value / step;
  return (clicks < 0 ? Math.floor(now + 0.01) - clicks : Math.ceil(now - 0.01) - clicks) * step;
}

/** Barra de progresso e de volume. O movimento mexe direto no estilo, sem redesenhar o React. */
export function Slider({ label, text, value, live, step, disabled, percent, onDrag, onChange }: Props) {
  const ref = useRef<HTMLDivElement>(null);
  const [dragging, setDragging] = useState(false);
  const read = () => (typeof value === "function" ? value() : value);
  const show = (v: number) => ref.current?.style.setProperty("--v", String(v));

  useEffect(() => {
    if (dragging) return;
    show(read());
    if (!live) return;
    return everyTick(() => show(read()));
  });

  // ------------------------------------------------------------- balão e rodinha
  const tip = useRef<HTMLSpanElement>(null);
  const [tipped, setTipped] = useState(false);
  const timer = useRef(0);
  /** valor já pedido: a rodinha gira mais rápido do que o player responde */
  const asked = useRef<number | null>(null);
  const turned = useRef(0);
  useEffect(() => () => clearTimeout(timer.current), []);
  const say = (v: number) => {
    if (!percent) return;
    tip.current!.textContent = `${Math.round(v * 100)}%`;
    setTipped(true);
    clearTimeout(timer.current);
    timer.current = window.setTimeout(() => {
      setTipped(false);
      asked.current = null;
      turned.current = 0;
    }, 900);
  };
  const set = (v: number) => {
    const to = Math.min(1, Math.max(0, v));
    asked.current = to;
    say(to);
    onChange(to);
  };
  const wheel = (e: WheelEvent) => {
    if (!percent || disabled || dragging || e.ctrlKey || !e.deltaY) return;
    const to = turn(e, turned, asked.current ?? read(), step);
    if (to !== null) set(to);
  };

  const at = (e: PointerEvent) => {
    const r = ref.current!.getBoundingClientRect();
    return Math.min(1, Math.max(0, (e.clientX - r.left) / r.width));
  };
  const move = (e: PointerEvent) => {
    const v = at(e);
    show(v);
    say(v);
    onDrag?.(v);
  };
  const key = (e: KeyboardEvent) => {
    const d = { ArrowRight: step, ArrowUp: step, ArrowLeft: -step, ArrowDown: -step }[e.key];
    if (!d || e.ctrlKey || disabled) return;
    e.preventDefault();
    e.stopPropagation();
    set((percent ? asked.current ?? read() : read()) + d);
  };

  return (
    <div
      ref={ref}
      className={`slider${dragging ? " dragging" : ""}`}
      role="slider"
      tabIndex={disabled ? -1 : 0}
      aria-label={label}
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={Math.round(read() * 100)}
      aria-valuetext={text}
      aria-disabled={disabled}
      onKeyDown={key}
      onWheel={wheel}
      onPointerDown={(e) => {
        if (disabled || e.button) return;
        e.currentTarget.setPointerCapture(e.pointerId);
        setDragging(true);
        move(e);
      }}
      onPointerMove={(e) => dragging && move(e)}
      onPointerUp={(e) => {
        if (!dragging) return;
        setDragging(false);
        onDrag?.(null);
        asked.current = at(e);
        onChange(at(e));
      }}
      onPointerCancel={() => (setDragging(false), onDrag?.(null))}
    >
      <div className="rail"><div className="fill" /></div>
      <div className="knob" />
      {percent && <span className="tip" ref={tip} data-show={tipped || dragging || undefined} aria-hidden />}
    </div>
  );
}
