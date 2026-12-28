import { invoke } from "@tauri-apps/api/core";
import { Pause, Pencil, Play } from "lucide-react";
import { useEffect, useState } from "react";
import { Art } from "./Art";
import { ask, attempt, fmt, library, naming, notify, plural, renameSongs, send, state, usePart, useValue, type NewName } from "./store";

type Copy = { id: string; quality: string; size: number; file: string; lists: string[]; lyrics: boolean };
type Group = { sure: boolean; why: string; items: Copy[] };
type Name = NewName & { file: string; new_file: string | null; why: string; on: boolean };
type Report = { groups: Group[]; names: Name[] };

const mb = (n: number) => `${(n / 1e6).toLocaleString("pt-BR", { maximumFractionDigits: 1 })} MB`;
const keyOf = (g: Group) => g.items.map((c) => c.id).sort().join();
const and = (all: string[]) => new Intl.ListFormat("pt-BR").format(all);

export function Organize({ covered }: { covered: boolean }) {
  const lib = useValue(library);
  const [tab, setTab] = useState<"dup" | "names">("dup");
  const [found, setFound] = useState<Report | null>(null);
  const [again, setAgain] = useState(0);
  const [busy, setBusy] = useState(false);
  /** qual fica, nos grupos em que a sugestão foi trocada */
  const [keep, setKeep] = useState<Record<string, string>>({});
  /** nomes marcados ou editados à mão */
  const [mine, setMine] = useState<Record<string, Partial<Name>>>({});

  // a biblioteca muda várias vezes seguidas enquanto as durações são lidas: espera assentar
  useEffect(() => {
    let live = true;
    const t = setTimeout(() => void attempt(invoke<Report>("organize")).then((r) => live && r && setFound(r)), found ? 250 : 0);
    return () => {
      live = false;
      clearTimeout(t);
    };
  }, [lib.tracks, lib.playlists, again]);

  const names = found?.names.map((n) => ({ ...n, ...mine[n.id] })) ?? [];
  const picked = names.filter((n) => n.on && n.new_file);
  const change = (id: string, to: Partial<Name>) => setMine((m) => ({ ...m, [id]: { ...m[id], ...to } }));

  const apart = async (g: Group) => {
    const set = (on: boolean) => attempt(invoke("set_distinct", { ids: g.items.map((c) => c.id), on }).then(() => true));
    if (!(await set(true))) return;
    setAgain((n) => n + 1);
    notify("Não aparecem mais juntas aqui.", () => void set(false).then(() => setAgain((n) => n + 1)));
  };

  const askKeep = (g: Group, stays: Copy) => {
    const gone = g.items.filter((c) => c !== stays);
    const one = gone.length === 1;
    const lists = [...new Set(gone.flatMap((c) => c.lists))].filter((l) => !stays.lists.includes(l));
    const text = [
      `Fica: ${stays.file} (${stays.quality}).`,
      `${one ? "Sai" : "Saem"}: ${and(gone.map((c) => `${c.file} (${c.quality})`))}.`,
      lists.length && `A que fica entra no lugar ${one ? "dela" : "delas"} em ${and(lists)}.`,
      !stays.lyrics && gone.some((c) => c.lyrics) && "A letra passa para a que fica.",
      `${one ? "Ela também some" : "Elas também somem"} do celular. Dá para recuperar pela Lixeira do Windows.`,
    ];
    ask.set({
      title: "Mandar para a Lixeira?", text: text.filter(Boolean).join("\n"), value: "", action: "Mandar para a Lixeira",
      done: async () => {
        setBusy(true);
        try {
          await invoke("keep_only", { keep: stays.id, gone: gone.map((c) => c.id) });
          notify(`${plural(gone.length)} ${one ? "foi" : "foram"} para a Lixeira.`);
        } catch (e) {
          return String(e);
        } finally {
          setBusy(false);
        }
      },
    });
  };

  const fix = async () => {
    if (!picked.length) return notify("Marque pelo menos um nome.");
    setBusy(true);
    const why = await renameSongs(picked.map(({ id, artist, title }) => ({ id, artist, title })));
    setBusy(false);
    setMine({});
    if (why) notify(why);
  };

  return (
    <main className="panel settings organize" inert={covered}>
      <h1>Organizar</h1>
      <div className="choice" role="group" aria-label="O que organizar">
        <button aria-pressed={tab === "dup"} onClick={() => setTab("dup")}>Repetidas</button>
        <button aria-pressed={tab === "names"} onClick={() => setTab("names")}>Nomes</button>
      </div>
      {!found ? <p className="note wait">Procurando…</p> : tab === "dup" ? <>
        {!found.groups.length && <p className="note wait">Nenhuma música repetida.</p>}
        {[true, false].map((sure) => {
          const groups = found.groups.filter((g) => g.sure === sure);
          return groups.length > 0 && (
            <section key={String(sure)} aria-label={sure ? "Repetidas" : "Confira ouvindo"}>
              <h2>{sure ? "Repetidas" : "Confira ouvindo"}</h2>
              {groups.map((g) => {
                const id = keyOf(g);
                const stays = g.items.find((c) => c.id === keep[id]) ?? g.items[0];
                return (
                  <div className="twins" key={id} role="radiogroup" aria-label="Qual fica">
                    <header>
                      <p className="note">{g.why}</p>
                      <button className="text" disabled={busy} onClick={() => void apart(g)}>Não são repetidas</button>
                      <button className="soft" disabled={busy} onClick={() => askKeep(g, stays)}>Ficar só com a marcada</button>
                    </header>
                    {g.items.map((c) => (
                      <Twin key={c.id} copy={c} group={id} stays={c === stays} onKeep={() => setKeep({ ...keep, [id]: c.id })} />
                    ))}
                  </div>
                );
              })}
            </section>
          );
        })}
      </> : !names.length ? <p className="note wait">Nenhum nome para corrigir.</p> : (
        <section aria-label="Nomes">
          <div className="fix">
            <p className="note">O arquivo é renomeado, com a letra junto. O número do começo não muda.</p>
            <button className="solid" disabled={busy} onClick={() => void fix()}>
              Corrigir {picked.length} {picked.length === 1 ? "nome" : "nomes"}
            </button>
          </div>
          {names.map((n) => (
            <div className="rename" key={n.id}>
              <input type="checkbox" checked={n.on && !!n.new_file} disabled={!n.new_file} aria-label={`Corrigir ${n.file}`}
                onChange={(e) => change(n.id, { on: e.target.checked })} />
              <div>
                {n.new_file && <p className="note">{n.file}</p>}
                <p>{n.new_file ?? n.file}</p>
                <p className="why">{n.why}</p>
              </div>
              <button className="icon" title="Editar nome" onClick={() => naming.set({
                id: n.id, artist: n.artist, title: n.title,
                use: (to, file) => change(n.id, { artist: to.artist, title: to.title, new_file: file === n.file ? null : file, on: true }),
              })}><Pencil size={17} /></button>
            </div>
          ))}
        </section>
      )}
    </main>
  );
}

function Twin({ copy, group, stays, onKeep }: { copy: Copy; group: string; stays: boolean; onKeep: () => void }) {
  const t = useValue(library).tracks.get(copy.id);
  const s = { id: usePart(state, (s) => s.id), playing: usePart(state, (s) => s.playing) };
  if (!t) return null;
  const playing = s.playing && s.id === t.id;
  const where = [copy.lists.length ? `Em ${and(copy.lists)}` : "Em nenhuma playlist", copy.lyrics && "com letra"];
  return (
    <label className="twin" data-stays={stays || undefined}>
      <input type="radio" name={group} checked={stays} onChange={onKeep} />
      <Art track={t} />
      <button type="button" className="icon" title={playing ? "Pausar" : "Ouvir"}
        onClick={() => send(s.id === t.id ? { cmd: "toggle" } : { cmd: "listen", id: t.id, pos: 0 })}>
        {playing ? <Pause size={17} fill="currentColor" /> : <Play size={17} fill="currentColor" />}
      </button>
      <div>
        <p>{t.artist ? `${t.title} — ${t.artist}` : t.title}</p>
        <p className="note">{[copy.quality, mb(copy.size), t.duration > 0 && fmt(t.duration)].filter(Boolean).join(" · ")} · {copy.file}</p>
        <p className="note">{where.filter(Boolean).join(" · ")}</p>
      </div>
      {stays && <span className="stays">Fica</span>}
    </label>
  );
}
