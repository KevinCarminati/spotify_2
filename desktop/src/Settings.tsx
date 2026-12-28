import { invoke } from "@tauri-apps/api/core";
import { FolderOpen, FolderPlus, QrCode, X } from "lucide-react";
import { EqualizerSetting, FadeSetting } from "./Equalizer";
import { useEffect, useState, type ReactNode } from "react";
import { askForget, FindButton, searchNote, useLoose } from "./Albums";
import { usePhoneSettings } from "./Phone";
import { albums, albumSearch, attempt, library, notify, plural, prefs, rescan, setPrefs, useValue, type Prefs } from "./store";

type Info = {
  folders: { path: string; name: string; count: number; exists: boolean }[];
  subfolders: boolean;
  missing: { title: string; artist: string; path: string; lists: string[] }[];
  backup: number | null;
  version: string;
};

const SEARCH: [Prefs["lyricsSearch"], string, string][] = [
  ["manual", "Quando eu clicar", "Só procura quando você pede."],
  ["auto", "Automática", "Procura ao tocar uma música sem letra e só guarda se tiver certeza."],
  ["off", "Desligada", "Nada é procurado na internet."],
];

function when(sec: number) {
  const d = new Date(sec * 1000);
  const day = (x: Date) => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
  const ago = Math.round((day(new Date()) - day(d)) / 86_400_000);
  const date = ago === 0 ? "hoje" : ago === 1 ? "ontem" : d.toLocaleDateString("pt-BR");
  return `${date}, ${d.toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" })}`;
}

export function Line({ title, note, children }: { title: ReactNode; note?: ReactNode; children?: ReactNode }) {
  return (
    <div className="setting">
      <div><p>{title}</p>{note && <p className="note">{note}</p>}</div>
      {children}
    </div>
  );
}

/** "Nivelar o volume": enquanto mede, mostra quantas já foram. */
function Leveling() {
  const on = useValue(prefs).level;
  const [[done, all], setMeasured] = useState([0, 0]);
  useEffect(() => {
    if (!on) return;
    let timer = 0, gone = false;
    const look = async () => {
      const m = await attempt(invoke<[number, number]>("level_progress"));
      if (gone || !m) return;
      setMeasured(m);
      timer = window.setTimeout(look, m[0] < m[1] ? 1000 : 5000);
    };
    void look();
    return () => { gone = true; clearTimeout(timer); };
  }, [on]);
  const measuring = on && done < all;
  return (
    <Line title="Nivelar o volume" note={<>
      {!on ? "Cada música toca no volume em que foi gravada."
        : measuring ? `Medindo as músicas: ${done.toLocaleString("pt-BR")} de ${all.toLocaleString("pt-BR")}. As que faltam tocam como antes.`
        : "As músicas tocam todas com o mesmo volume, sem mudar os arquivos."}
      {measuring && <span className="measuring"><i style={{ width: `${(done / all) * 100}%` }} /></span>}
    </>}>
      <button className="switch" role="switch" aria-checked={on} aria-label="Nivelar o volume" onClick={() => void setPrefs({ level: !on })} />
    </Line>
  );
}

function AlbumSettings() {
  const s = useValue(albumSearch);
  const loose = useLoose().length;
  const found = useValue(albums)?.some((a) => a.web);
  return (
    <section aria-labelledby="s-albuns">
      <h2 id="s-albuns">Álbuns</h2>
      <Line title="Procurar os álbuns" note={searchNote(s) || `${plural(loose)} sem álbum. Só o título e o artista são enviados ao MusicBrainz.`}>
        <FindButton className="soft">Procurar</FindButton>
      </Line>
      <Line title="Esquecer os álbuns achados" note={found ? "Apaga do Gambify os álbuns e as capas que vieram da internet. O que você definiu à mão continua." : "Não há álbuns vindos da internet."}>
        <button className="soft" disabled={!found} onClick={askForget}>Esquecer</button>
      </Line>
    </section>
  );
}

export function Settings({ covered }: { covered: boolean }) {
  const lib = useValue(library);
  const pref = useValue(prefs);
  const [info, setInfo] = useState<Info | null>(null);
  const [listing, setListing] = useState(false);
  const [busy, setBusy] = useState(false);
  useEffect(() => void attempt(invoke<Info>("settings")).then((i) => i && setInfo(i)), [lib]);

  /** Mudanças nas pastas releem a biblioteca: uma de cada vez. */
  const change = async <T,>(run: () => Promise<T>) => {
    if (busy) return;
    setBusy(true);
    const r = await attempt(run());
    setBusy(false);
    return r;
  };
  const add = async () => {
    if (await change(() => invoke<boolean>("folder_add"))) notify("Pasta adicionada.");
  };
  const remove = (path: string, name: string) =>
    change(() => invoke("folder_remove", { path }).then(() => notify(`“${name}” saiu da lista. Nenhum arquivo foi apagado.`)));
  const mode = SEARCH.find((m) => m[0] === pref.lyricsSearch) ?? SEARCH[0];
  const lost = info?.missing.length ?? 0;
  const phone = usePhoneSettings(info?.folders ?? []);

  return (
    <main className="panel settings" inert={covered}>
      <h1>Configurações</h1>
      {info && <>
        <section aria-labelledby="s-musicas" aria-busy={busy}>
          <h2 id="s-musicas">Músicas</h2>
          {info.folders.map((f) => (
            <Line key={f.path} title={f.name} note={<>{f.path} · {f.exists ? plural(f.count).replace(" ", "\u00a0") : <b>pasta não encontrada</b>}</>}>
              <button className="icon" title={`Tirar “${f.name}” da lista`} disabled={busy} onClick={() => void remove(f.path, f.name)}><X size={18} /></button>
            </Line>
          ))}
          <Line title="" note={info.folders.length ? "Tirar uma pasta daqui não apaga nenhum arquivo, e as músicas continuam nas playlists." : "Escolha onde ficam as suas músicas."}>
            <button className="soft" disabled={busy} onClick={() => void add()}><FolderPlus size={17} /> Adicionar pasta</button>
          </Line>
          <Line title="Incluir subpastas" note="Procura também nas pastas dentro das que você escolheu.">
            <button className="switch" role="switch" aria-checked={info.subfolders} aria-label="Incluir subpastas" disabled={busy}
              onClick={() => void change(() => invoke("folder_sub", { on: !info.subfolders }))} />
          </Line>
          <Line title={lost ? `${lost} ${lost === 1 ? "arquivo não encontrado" : "arquivos não encontrados"}` : "Todos os arquivos foram encontrados"}
            note={lost === 1 ? "Continua nas suas playlists, em cinza, até ser achado." : lost ? "Continuam nas suas playlists, em cinza, até serem achados." : undefined}>
            {lost > 0 && <button className="soft" aria-expanded={listing} onClick={() => setListing(!listing)}>{listing ? "Esconder" : "Ver quais"}</button>}
            <button className="soft" disabled={busy} onClick={() => void change(rescan)}>Procurar</button>
          </Line>
          {listing && lost > 0 && (
            <ul className="lost">
              {info.missing.map((t) => (
                <li key={t.path}>
                  <p>{t.artist ? `${t.title} — ${t.artist}` : t.title}</p>
                  <p className="note">{t.path}{t.lists.length > 0 && ` · em ${t.lists.join(", ")}`}</p>
                </li>
              ))}
            </ul>
          )}
        </section>
        <section aria-labelledby="s-reproducao">
          <h2 id="s-reproducao">Reprodução</h2>
          <Leveling />
          <FadeSetting />
          <EqualizerSetting />
        </section>
        <AlbumSettings />
        <section aria-labelledby="s-letras">
          <h2 id="s-letras">Letras</h2>
          <Line title="Busca online" note={mode[2]}>
            <div className="choice" role="group" aria-label="Busca online">
              {SEARCH.map(([m, name]) => (
                <button key={m} aria-pressed={m === mode[0]} onClick={() => void setPrefs({ lyricsSearch: m })}>{name}</button>
              ))}
            </div>
          </Line>
        </section>
        {phone && (
          <section aria-labelledby="s-celular">
            <h2 id="s-celular">Celular</h2>
            <Line title={phone.title} note={phone.note}>
              {phone.phone ? <button className="soft" onClick={phone.forget}>Esquecer este celular</button>
                : <button className="soft" onClick={phone.connect}><QrCode size={17} /> Conectar</button>}
            </Line>
            {phone.phone && (
              <Line title="Músicas vindas do celular" note={phone.folder ? `Entram na pasta “${phone.folder}”.` : "Adicione uma pasta em Músicas para poder receber."}>
                {phone.change && <button className="soft" onClick={phone.change}>Trocar pasta</button>}
              </Line>
            )}
          </section>
        )}
        <section aria-labelledby="s-copias">
          <h2 id="s-copias">Cópias de segurança</h2>
          <Line title={info.backup ? `Última: ${when(info.backup)}` : "Nenhuma ainda"}
            note="Playlists e favoritas. Uma por dia, e as 7 últimas são guardadas.">
            {info.backup && <button className="soft" onClick={() => void attempt(invoke("open_backups"))}><FolderOpen size={17} /> Abrir pasta</button>}
          </Line>
        </section>
        <section aria-labelledby="s-sobre">
          <h2 id="s-sobre">Sobre</h2>
          <Line title={`${lib.name} ${info.version}`} note={`${plural(lib.order.length)} na biblioteca`} />
        </section>
      </>}
    </main>
  );
}
