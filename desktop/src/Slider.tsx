import { useEffect, useRef, useState, type KeyboardEvent, type PointerEvent } from "react";
import { everyTick } from "./store";

type Props = {
  label: string;
  text: string;
  /** valor de 0 a 1; função = lido 4 vezes por segundo enquanto `live` */
  value: number | (() => number);
  live?: boolean;
  step: number;
  disabled?: boolean;
  onDrag?: (v: number | null) => void;
  onChange: (v: number) => void;
};

/** Barra de progresso e de volume. O movimento mexe direto no estilo, sem redesenhar o React. */
export function Slider({ label, text, value, live, step, disabled, onDrag, onChange }: Props) {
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

  const at = (e: PointerEvent) => {
    const r = ref.current!.getBoundingClientRect();
    return Math.min(1, Math.max(0, (e.clientX - r.left) / r.width));
  };
  const move = (e: PointerEvent) => {
    const v = at(e);
    show(v);
    onDrag?.(v);
  };
  const key = (e: KeyboardEvent) => {
    const d = { ArrowRight: step, ArrowUp: step, ArrowLeft: -step, ArrowDown: -step }[e.key];
    if (!d || e.ctrlKey || disabled) return;
    e.preventDefault();
    e.stopPropagation();
    onChange(Math.min(1, Math.max(0, read() + d)));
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
        onChange(at(e));
      }}
      onPointerCancel={() => (setDragging(false), onDrag?.(null))}
    >
      <div className="rail"><div className="fill" /></div>
      <div className="knob" />
    </div>
  );
}
