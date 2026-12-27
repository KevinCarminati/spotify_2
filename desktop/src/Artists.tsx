import { Fragment, useRef } from "react";
import { library, plain, showArtist, type Track } from "./store";

// Duplas com "&" são um artista só; estes têm vírgula no próprio nome.
const WHOLE = /^(tyler, the creator|earth, wind & fire)/i;
const NAME = /^.+?(?=\s*[,;]|\s+(?:feat|ft)\.?\s|$)/i;
const BETWEEN = /^(?:[\s,;]+|(?:feat|ft)\.?\s)+/i;

/** "Future, Juice WRLD" → os nomes e o que vem depois de cada um. */
function split(text: string) {
  const out: { name: string; after: string }[] = [];
  for (let rest = text.trim(); rest; ) {
    const name = WHOLE.exec(rest)?.[0] ?? NAME.exec(rest)?.[0] ?? rest;
    const after = BETWEEN.exec(rest.slice(name.length))?.[0] ?? "";
    out.push({ name, after });
    rest = rest.slice(name.length + after.length);
  }
  return out;
}

const known = new Map<string, { name: string; key: string }[]>();
/** Artistas de uma música. `key` junta "Playboi carti" e "Playboi Carti". */
export function artistsOf(text: string) {
  let a = known.get(text);
  if (!a) known.set(text, (a = split(text).map(({ name }) => ({ name, key: plain(name) })).filter((x) => /[^\s,;]/.test(x.name))));
  return a;
}

/** Todas as músicas que estão em alguma lista: as mais novas primeiro e, depois, as que só estão em playlists. */
export function everySong(lib: ReturnType<typeof library.get>): Track[] {
  const ids = new Set([...lib.order, ...lib.playlists.flatMap((p) => p.tracks)]);
  return [...ids].flatMap((id) => lib.tracks.get(id) ?? []);
}

/** Põe em destaque o trecho procurado. */
export function Hit({ text, words }: { text: string; words: string[] }) {
  // sem acento, o texto pode mudar de tamanho: compara letra por letra
  const flat = [...text].map(plain);
  const at = (w: string) => {
    for (let i = 0; i < flat.length; i++) {
      let got = "";
      for (let j = i; j < flat.length && got.length < w.length; j++) {
        got += flat[j];
        if (got.length >= w.length && got.startsWith(w)) return [i, j + 1];
      }
    }
  };
  const hit = words.map(at).find(Boolean);
  if (!hit) return <>{text}</>;
  const chars = [...text];
  return <>{chars.slice(0, hit[0]).join("")}<mark>{chars.slice(hit[0], hit[1]).join("")}</mark>{chars.slice(hit[1]).join("")}</>;
}

/** Nomes dos artistas; cada um abre a página dele. `row`: dentro de uma linha, que também se seleciona e arrasta. */
export function ArtistLinks({ text, words = [], row }: { text: string; words?: string[]; row?: boolean }) {
  const from = useRef({ x: 0, y: 0 });
  return (
    <>
      {split(text).map(({ name, after }, i) => (
        <Fragment key={i}>
          {/* não é <button>: um botão some inteiro quando o texto é cortado com "…" */}
          <a role="link" className="artist-link" tabIndex={row ? undefined : 0} onKeyDown={(e) => e.key === "Enter" && showArtist(name)}
            onPointerDown={(e) => (from.current = { x: e.clientX, y: e.clientY })}
            onDoubleClick={(e) => e.stopPropagation()}
            onClick={(e) => {
              // com Ctrl ou Shift, ou no fim de um arrasto, quem responde é a linha
              const moved = e.detail > 0 && Math.hypot(e.clientX - from.current.x, e.clientY - from.current.y) >= 5;
              if (row && (e.ctrlKey || e.shiftKey || moved)) return;
              e.stopPropagation();
              showArtist(name);
            }}><Hit text={name} words={words} /></a>{after}
        </Fragment>
      ))}
    </>
  );
}
