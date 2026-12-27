import { X } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { capital } from "./store";

const lines = (s: string) =>
  s.split("\n").map((l) => l.trim()).filter((l) => l && l !== "♪" && !/^\[[^\]]*\]$/.test(l)).length;

type Props = {
  language: string; phrases: number; replacing: boolean; onClose: () => void;
  onPaste: (translation: string, original: string) => Promise<void>;
};

export function PasteTranslation({ language, phrases, replacing, onClose, onPaste }: Props) {
  const ref = useRef<HTMLDialogElement>(null);
  const [tr, setTr] = useState("");
  const [orig, setOrig] = useState("");
  const [error, setError] = useState("");
  useEffect(() => {
    ref.current!.showModal();
    ref.current!.querySelector("textarea")!.focus();
  }, []);
  const [a, b] = [lines(tr), lines(orig)];
  const apply = () => {
    if (!a) return setError("Cole a tradução na primeira caixa.");
    onPaste(tr, orig).then(onClose, (e) => setError(capital(e)));
  };
  return (
    <dialog ref={ref} className="paste" aria-label="Colar tradução" onClose={onClose} onKeyDown={(e) => e.stopPropagation()}>
      <div className="search-inner">
        <header><h2>Colar tradução</h2><button className="icon" title="Fechar" onClick={onClose}><X size={19} /></button></header>
        <div className="paste-boxes">
          <label>Tradução em {language.toLowerCase()}
            <textarea value={tr} spellCheck={false} placeholder="Uma linha por frase, na ordem da música."
              onChange={(e) => (setTr(e.target.value), setError(""))} /></label>
          <label>Letra original do mesmo site (opcional)
            <textarea value={orig} spellCheck={false}
              placeholder="Com ela, o app encaixa cada linha sozinho, mesmo se o refrão estiver escrito uma vez só ou as frases quebradas de outro jeito."
              onChange={(e) => setOrig(e.target.value)} /></label>
        </div>
        <footer>
          <p>{error ? <span className="error" role="alert">{error}</span> : a > 0 && <>
            {a} {a === 1 ? "linha colada" : "linhas coladas"} para {phrases} {phrases === 1 ? "frase" : "frases"}.
            {b > 0 && a !== b && ` O original tem ${b}: com números diferentes, o resultado pode sair desencontrado.`}
            {replacing && " A tradução atual será trocada (dá para desfazer)."}
          </>}</p>
          <button className="solid" onClick={apply}>Aplicar</button>
        </footer>
      </div>
    </dialog>
  );
}
