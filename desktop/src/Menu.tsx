import { Check, ChevronLeft, ChevronRight, type LucideIcon } from "lucide-react";
import { useEffect, useLayoutEffect, useRef, useState, type KeyboardEvent } from "react";

export type Item =
  | { label: string; icon?: LucideIcon; run: () => void; danger?: boolean; off?: boolean; on?: boolean }
  | { label: string; icon?: LucideIcon; items: Item[] }
  | "---";
export type MenuAt = { x: number; y: number; items: Item[] };

/** Menu de contexto. Submenus abrem no mesmo lugar, com um "voltar". */
export function Menu({ at, onClose }: { at: MenuAt; onClose: () => void }) {
  const ref = useRef<HTMLDivElement>(null);
  const [sub, setSub] = useState<{ label: string; items: Item[] } | null>(null);
  const items = sub?.items ?? at.items;

  useLayoutEffect(() => {
    const el = ref.current!;
    el.style.left = `${Math.max(8, Math.min(at.x, innerWidth - el.offsetWidth - 8))}px`;
    el.style.top = `${Math.max(8, Math.min(at.y, innerHeight - el.offsetHeight - 8))}px`;
    el.querySelector("button")?.focus({ preventScroll: true });
  }, [at, sub]);

  useEffect(() => {
    const back = document.activeElement as HTMLElement | null;
    const out = (e: Event) => !ref.current?.contains(e.target as Node) && onClose();
    addEventListener("pointerdown", out, true);
    addEventListener("wheel", out, { capture: true, passive: true });
    addEventListener("blur", onClose);
    return () => {
      removeEventListener("pointerdown", out, true);
      removeEventListener("wheel", out, true);
      removeEventListener("blur", onClose);
      if (!back?.closest(".menu")) back?.focus({ preventScroll: true });
    };
  }, []);

  const keys = (e: KeyboardEvent) => {
    e.stopPropagation();
    const all = [...ref.current!.querySelectorAll<HTMLElement>("button:enabled")];
    const i = all.indexOf(document.activeElement as HTMLElement);
    if (e.key === "Escape" || e.key === "Tab") onClose();
    else if (e.key === "ArrowDown") all[(i + 1) % all.length]?.focus();
    else if (e.key === "ArrowUp") all[(i - 1 + all.length) % all.length]?.focus();
    else if (e.key === "ArrowLeft" && sub) setSub(null);
    else return;
    e.preventDefault();
  };

  return (
    <div className="menu" role="menu" ref={ref} onKeyDown={keys} onContextMenu={(e) => e.preventDefault()}>
      {sub && (
        <button role="menuitem" className="back" onClick={() => setSub(null)}><ChevronLeft size={16} />{sub.label}</button>
      )}
      <div className="items">
        {items.map((it, i) => {
          if (it === "---") return <hr key={i} />;
          const Icon = it.icon;
          const more = "items" in it;
          return (
            <button key={i} role={!more && it.on !== undefined ? "menuitemradio" : "menuitem"} aria-checked={more ? undefined : it.on} disabled={!more && it.off} aria-haspopup={more || undefined}
              className={!more && it.danger ? "danger" : undefined}
              onClick={() => (more ? setSub(it) : (onClose(), it.run()))}>
              {Icon && <Icon size={16} />}<span>{it.label}</span>{!more && it.on && <Check size={15} />}{more && <ChevronRight size={15} />}
            </button>
          );
        })}
      </div>
    </div>
  );
}
