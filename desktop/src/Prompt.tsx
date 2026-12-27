import { useEffect, useRef, useState } from "react";

export type Ask = {
  title: string;
  /** sem `label`, não há campo: é só uma confirmação */
  label?: string;
  text?: string;
  value: string;
  action: string;
  /** ação que apaga: botão vermelho */
  danger?: boolean;
  /** terceira saída, entre cancelar e a ação principal (ex.: "Não salvar") */
  other?: { label: string; run: () => void };
  number?: { min: number; max: number };
  /** devolve o motivo se o valor não servir */
  done: (v: string) => Promise<string | void> | string | void;
};

/** Janelinha que pede um texto (nome da playlist) ou um número (posição). */
export function Prompt({ ask, onClose }: { ask: Ask; onClose: () => void }) {
  const ref = useRef<HTMLDialogElement>(null);
  const [v, setV] = useState(ask.value);
  const [error, setError] = useState("");
  useEffect(() => {
    ref.current!.showModal();
    ref.current!.querySelector("input")?.select();
  }, []);
  const submit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (ask.label && !v.trim()) return setError("Preencha este campo.");
    const why = await ask.done(v.trim());
    if (why) setError(why[0].toUpperCase() + why.slice(1) + ".");
    else onClose();
  };
  return (
    <dialog ref={ref} aria-label={ask.title} onClose={onClose} onKeyDown={(e) => e.stopPropagation()}
      onPointerDown={(e) => e.target === ref.current && onClose()}>
      <form onSubmit={submit} noValidate>
        <h2>{ask.title}</h2>
        {ask.text && <p className="ask-text">{ask.text}</p>}
        {ask.label && <><label htmlFor="ask">{ask.label}</label>
        <input id="ask" value={v} maxLength={120} autoComplete="off" spellCheck={false} aria-describedby="ask-error"
          {...(ask.number && { type: "number", ...ask.number })}
          onChange={(e) => (setV(e.target.value), setError(""))} /></>}
        <p id="ask-error" className="error" aria-live="polite">{error}</p>
        <div className="actions">
          <button type="button" className="text" onClick={onClose}>Cancelar</button>
          {ask.other && <button type="button" className="text" onClick={() => (onClose(), ask.other!.run())}>{ask.other.label}</button>}
          <button className={ask.danger ? "solid erase" : "solid"}>{ask.action}</button>
        </div>
      </form>
    </dialog>
  );
}
