import { X } from "lucide-react";
import { Art } from "./Art";
import { ArtistLinks } from "./Artists";
import { library, plural, queue, send, state, usePart, useValue } from "./store";

export function NowPlaying() {
  const { tracks } = useValue(library);
  const s = { id: usePart(state, (s) => s.id) };
  const q = useValue(queue);
  const track = tracks.get(s.id ?? "");
  return (
    <aside className="panel now-playing" aria-label="Tocando agora">
      {track ? (
        <div className="hero" key={track.id}>
          <Art track={track} big />
          <h2>{track.title}</h2>
          <p><ArtistLinks text={track.artist} /></p>
        </div>
      ) : (
        <p className="hint">A música que estiver tocando aparece aqui.</p>
      )}
      {q.items.length > 0 && (
        <section>
          <h3>A seguir <small>{plural(q.total)}</small></h3>
          <ul>
            {q.items.map((it) => {
              const t = tracks.get(it.id);
              return t && (
                <li key={it.key}>
                  <button className="next" onClick={() => send({ cmd: "queueJump", key: it.key })}>
                    <Art track={t} />
                    <span className="names"><strong>{t.title}</strong><span>{t.artist}</span></span>
                  </button>
                  <button className="icon" title="Tirar da fila" onClick={() => send({ cmd: "queueRemove", key: it.key })}>
                    <X size={16} />
                  </button>
                </li>
              );
            })}
          </ul>
        </section>
      )}
    </aside>
  );
}
