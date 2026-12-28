import { memo, useEffect, useState } from "react";
import type { Track } from "./store";

// Tons para músicas sem capa: variados, mas da mesma família quente do app.
const TONES: [number, number, number][] = [
  [196, 120, 32], [178, 74, 48], [150, 58, 74], [122, 72, 110], [84, 84, 128],
  [52, 104, 116], [58, 112, 84], [118, 116, 48], [160, 96, 60],
];

function hash(id: string) {
  let h = 2166136261;
  for (let i = 0; i < id.length; i++) h = Math.imul(h ^ id.charCodeAt(i), 16777619);
  return h >>> 0;
}
export const tone = (id: string) => TONES[hash(id) % TONES.length];

/** O que tem capa: uma música ou um álbum. */
export type Pic = Pick<Track, "id" | "cover" | "art">;

const asked = new Set<string>();

/**
 * Endereço da miniatura. Na primeira vez, espera um instante: ao rolar rápido, as linhas que só
 * passam pela tela não chegam a pedir a capa (senão seriam milhares de imagens para gerar).
 */
function useCover(track: Pic | undefined, size: number) {
  const src = track?.cover ? `http://capa.localhost/${size}/${track.art ? `@${track.art}` : track.id}` : "";
  const [ready, setReady] = useState("");
  const now = !src || asked.has(src) || ready === src;
  useEffect(() => {
    if (now) return;
    const t = setTimeout(() => (asked.add(src), setReady(src)), 120);
    return () => clearTimeout(t);
  }, [src, now]);
  return now ? src : "";
}

/** Capa da música. Sem capa, desenha o equalizador do ícone com barras próprias de cada música. */
export const Art = memo(function Art({ track, big }: { track?: Pic; big?: boolean }) {
  const src = useCover(track, big ? 480 : 96);
  if (track?.cover) {
    if (!src) return <span className="art" />;
    return <img className="art" src={src} alt="" loading="lazy" decoding="async" draggable={false} />;
  }
  const h = hash(track?.id ?? "");
  const [r, g, b] = track ? tone(track.id) : [56, 56, 56];
  return (
    <svg className="art" viewBox="0 0 40 40" aria-hidden style={{ background: `rgb(${r} ${g} ${b})` }}>
      {[0, 1, 2, 3, 4].map((i) => {
        const len = 7 + ((h >>> (i * 5)) & 31) * 0.5;
        return <rect key={i} x={9 + i * 4.8} y={20 - len / 2} width="2.8" height={len} rx="1.4" />;
      })}
    </svg>
  );
});
