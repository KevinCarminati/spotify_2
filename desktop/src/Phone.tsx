import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { RefreshCw, X } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { ask, attempt, library, linkInfo, menu, notify, pairing, syncing, useValue, type LinkInfo } from "./store";

const refresh = () => invoke<LinkInfo>("link_info").then((i) => {
  const before = linkInfo.get();
  linkInfo.set(i);
  if (i.last !== before?.last && i.summary.length) syncing.set("done");
  else if (syncing.get() === "wait" && before?.waiting && !i.waiting) syncing.set(i.progress ? null : "late");
}, () => linkInfo.set(null));

export const startSync = () => void attempt(invoke("link_start").then(() => syncing.set("wait")));

/** Mantém a situação do celular em dia. Devolve como parar. */
export function watchPhone() {
  void refresh();
  const off = listen("link", () => void refresh());
  // "há 5 dias" e as mudanças a enviar também andam sozinhas
  const lib = library.subscribe(() => void refresh());
  const clock = setInterval(() => void refresh(), 60_000);
  return () => {
    void off.then((f) => f());
    lib();
    clearInterval(clock);
  };
}

export function ago(sec: number) {
  const min = Math.floor((Date.now() / 1000 - sec) / 60);
  if (min < 1) return "Agora mesmo";
  if (min < 60) return `Há ${min} min`;
  const h = Math.floor(min / 60);
  if (h < 24) return `Há ${h} h`;
  const d = Math.floor(h / 24);
  return `Há ${d} ${d === 1 ? "dia" : "dias"}`;
}

function note(i: LinkInfo) {
  if (!i.phone) return "Nenhum celular ainda";
  if (i.waiting) return "Toque em Sincronizar no celular";
  if (i.progress) {
    const { step, done, total } = i.progress;
    if (step === "ask") return "Responda no celular";
    if (step === "lists" || !total) return "Playlists, favoritas e letras";
    return `${step === "receive" ? "Recebendo" : "Copiando"} ${Math.min(done + 1, total)} de ${total}`;
  }
  if (!i.last) return "Ainda não sincronizado";
  return `${ago(i.last)} · ${i.pending ? `${i.pending} para enviar` : "tudo em dia"}`;
}

/** Botão da barra lateral. */
export function SyncButton({ small }: { small: boolean }) {
  const info = useValue(linkInfo);
  if (!info) return null;
  const p = info.progress;
  const click = () => {
    if (p) void attempt(invoke("link_cancel")).then(() => notify("Sincronização cancelada. A próxima continua de onde parou."));
    else if (info.waiting) void attempt(invoke("link_cancel"));
    else if (!info.phone) pairing.set(true);
    else startSync();
  };
  const busy = p || info.waiting;
  const label = busy ? "Cancelar" : "Sincronizar";
  return (
    <button className="gear sync" title={small ? `${label} · ${note(info)}` : undefined} onClick={click}>
      {busy ? <X size={20} /> : <RefreshCw size={20} />}
      <span className="names"><strong>{label}</strong><span>{note(info)}</span>
        {p && <i className="sync-bar"><i style={{ width: `${p.total ? (100 * p.done) / p.total : 0}%` }} /></i>}
      </span>
    </button>
  );
}

/** Depois do clique no PC: esperar o toque no celular e, no fim, o resumo. */
export function SyncDialog({ step }: { step: "wait" | "late" | "done" }) {
  const ref = useRef<HTMLDialogElement>(null);
  const info = useValue(linkInfo);
  useEffect(() => ref.current!.showModal(), []);
  const close = () => {
    syncing.set(null);
    if (step === "wait") void attempt(invoke("link_cancel"));
  };
  const title = { wait: "Agora toque em Sincronizar no celular", late: "O celular não apareceu", done: "Sincronização terminada" }[step];
  return (
    <dialog ref={ref} className="pair" aria-label={title} onCancel={(e) => (e.preventDefault(), close())} onKeyDown={(e) => e.stopPropagation()}
      onPointerDown={(e) => e.target === ref.current && step !== "wait" && close()}>
      <div>
        <h2>{title}</h2>
        <p className="ask-text" aria-live="polite">{step === "done" ? info?.summary.join("\n")
          : step === "wait" ? "Abra o app nele, no mesmo Wi-Fi. O PC espera por 2 minutos."
            : "Clique em Tentar de novo e, no celular, toque em Sincronizar. Os dois precisam estar no mesmo Wi-Fi."}</p>
        <p className="error" aria-live="polite">{step === "wait" && info?.error && `${info.error[0].toUpperCase()}${info.error.slice(1)}.`}</p>
        <div className="actions">
          <button className={step === "done" ? "solid" : "text"} onClick={close}>{step === "wait" ? "Cancelar" : "Fechar"}</button>
          {step === "late" && <button className="solid" onClick={startSync}>Tentar de novo</button>}
        </div>
      </div>
    </dialog>
  );
}

type Code = { code: boolean[][]; seconds: number };

/** Janela com o QR code. Fecha o pareamento ao sair. */
export function Pair({ onClose }: { onClose: () => void }) {
  const ref = useRef<HTMLDialogElement>(null);
  const [code, setCode] = useState<Code | null>(null);
  const [left, setLeft] = useState(0);
  const [error, setError] = useState("");
  const info = useValue(linkInfo);
  const before = useRef(info?.phone?.since);
  const start = () => {
    setError("");
    void invoke<Code>("link_pair").then((c) => (setCode(c), setLeft(c.seconds)), (e) => setError(`${e}`));
  };
  useEffect(() => {
    ref.current!.showModal();
    start();
    const t = setInterval(() => setLeft((n) => Math.max(0, n - 1)), 1000);
    return () => {
      clearInterval(t);
      void invoke("link_pair_stop");
    };
  }, []);
  const phone = info?.phone;
  useEffect(() => {
    if (!phone || phone.since === before.current) return;
    notify(`“${phone.name}” conectado.`);
    onClose();
  }, [phone?.since]);
  const size = code?.code.length ?? 0;
  const path = code?.code.flatMap((r, y) => r.map((on, x) => (on ? `M${x} ${y}h1v1h-1z` : ""))).join("");
  return (
    <dialog ref={ref} className="pair" aria-label="Conectar o celular" onClose={onClose} onKeyDown={(e) => e.stopPropagation()}
      onPointerDown={(e) => e.target === ref.current && onClose()}>
      <div>
        <h2>Conectar o celular</h2>
        <p className="ask-text">No celular, no mesmo Wi-Fi, toque em Sincronizar e aponte a câmera para este código. Só precisa fazer isso uma vez.</p>
        <div className="qr" data-old={left === 0 || undefined}>
          {code && <svg viewBox={`-4 -4 ${size + 8} ${size + 8}`} role="img" aria-label="QR code" shapeRendering="crispEdges"><path d={path} /></svg>}
          {code && left === 0 && <button className="solid" onClick={start}>Gerar outro código</button>}
        </div>
        <p className="error" aria-live="polite">{error}</p>
        <div className="actions">
          <span className="note">{code && left > 0 && `Vale por ${Math.floor(left / 60)}:${String(left % 60).padStart(2, "0")}`}</span>
          <button className="text" onClick={onClose}>Fechar</button>
        </div>
      </div>
    </dialog>
  );
}

const askForget = (name: string) => ask.set({
  title: "Esquecer este celular?", value: "", action: "Esquecer", danger: true,
  text: `“${name}” não vai mais poder sincronizar com este PC. As músicas dos dois continuam onde estão. Para voltar a sincronizar, conecte pelo QR code de novo.`,
  done: () => invoke("link_forget").then(() => notify("Celular esquecido."), String),
});

/** Linhas de Configurações › Celular. */
export function usePhoneSettings(folders: { path: string; name: string }[]) {
  const info = useValue(linkInfo);
  if (!info) return null;
  const folder = folders.find((f) => f.path === info.folder);
  const change = (e: React.MouseEvent) => menu.set({
    x: e.clientX, y: e.clientY,
    items: folders.map((f) => ({
      label: f.name, on: f.path === info.folder, run: () => void attempt(invoke("link_folder", { path: f.path })).then(refresh),
    })),
  });
  return {
    phone: info.phone,
    title: info.phone?.name ?? "Nenhum celular conectado",
    note: info.error ? `${info.error}.` : info.phone ? note(info) : "Copia músicas, playlists e letras entre os dois, na rede de casa.",
    connect: () => pairing.set(true),
    forget: () => askForget(info.phone!.name),
    folder: folder?.name,
    change: folders.length > 1 ? change : undefined,
  };
}
