import { invoke } from "@tauri-apps/api/core";
import { useEffect, useRef, useState } from "react";
import { capital, renameSongs, type NewName } from "./store";

/** Editar o nome de uma música. Com `use`, só devolve o nome (tela Organizar); sem ele, renomeia o arquivo. */
export type Naming = NewName & { use?: (n: NewName, file: string) => void };

export function EditName({ song, onClose }: { song: Naming; onClose: () => void }) {
  const ref = useRef<HTMLDialogElement>(null);
  const [artist, setArtist] = useState(song.artist);
  const [title, setTitle] = useState(song.title);
  const [file, setFile] = useState("");
  const [error, setError] = useState("");
  const busy = useRef(false);
  const name = { id: song.id, artist: artist.trim(), title: title.trim() };
  useEffect(() => {
    ref.current!.showModal();
    ref.current!.querySelector<HTMLInputElement>("#edit-title")!.select();
  }, []);
  // o nome do arquivo e o que não pode ser usado: quem decide é o Rust
  useEffect(() => {
    let live = true;
    invoke<string>("name_check", { name }).then(
      (f) => live && (setFile(f), setError("")),
      (e) => live && (setFile(""), setError(capital(e))));
    return () => void (live = false);
  }, [artist, title]);

  const submit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (busy.current) return;
    busy.current = true;
    try {
      const f = await invoke<string>("name_check", { name });
      if (song.use) song.use(name, f);
      else {
        const why = await renameSongs([name]);
        if (why) return setError(why);
      }
      onClose();
    } catch (e) {
      setError(capital(e));
    } finally {
      busy.current = false;
    }
  };
  return (
    <dialog ref={ref} className="edit-name" aria-label="Editar nome" onClose={onClose} onKeyDown={(e) => e.stopPropagation()}
      onPointerDown={(e) => e.target === ref.current && onClose()}>
      <form onSubmit={submit} noValidate>
        <h2>Editar nome</h2>
        <label htmlFor="edit-artist">Artista</label>
        <input id="edit-artist" value={artist} maxLength={150} autoComplete="off" spellCheck={false} onChange={(e) => setArtist(e.target.value)} />
        <label htmlFor="edit-title">Título</label>
        <input id="edit-title" value={title} maxLength={150} autoComplete="off" spellCheck={false} aria-describedby="edit-error"
          onChange={(e) => setTitle(e.target.value)} />
        <p className="file-name">{file && <>Arquivo: <b>{file}</b></>}</p>
        <p id="edit-error" className="error" aria-live="polite">{error}</p>
        <div className="actions">
          <button type="button" className="text" onClick={onClose}>Cancelar</button>
          <button className="solid">{song.use ? "Usar este nome" : "Salvar"}</button>
        </div>
      </form>
    </dialog>
  );
}
