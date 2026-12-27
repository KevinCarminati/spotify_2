import { invoke } from "@tauri-apps/api/core";
import { useEffect, useState } from "react";
import { tone } from "./Art";
import { NowPlaying } from "./NowPlaying";
import { PlayerBar } from "./PlayerBar";
import { Settings } from "./Settings";
import { Sidebar, type Page } from "./Sidebar";
import { Menu } from "./Menu";
import { Prompt } from "./Prompt";
import { Editor } from "./Editor";
import { EditName } from "./EditName";
import { LyricsPanel } from "./Lyrics";
import { LyricsSearch } from "./LyricsSearch";
import { Organize } from "./Organize";
import {
  ask, drag, editing, FAVORITES, lastPlace, library, lyricsAt, lyricsSearch, menu, naming, rescan, send, showLyrics, state, toast, undo, useValue,
} from "./store";
import { TrackList } from "./TrackList";

function useSaved<T>(key: string, initial: T) {
  const [v, set] = useState<T>(() => {
    try {
      return JSON.parse(localStorage.getItem(key) ?? "") as T;
    } catch {
      return initial;
    }
  });
  return [v, (next: T) => (localStorage.setItem(key, JSON.stringify(next)), set(next))] as const;
}

/** Tinge o fundo com a cor da capa (ou com o tom da música, se ela não tiver capa). */
function useTint() {
  const id = useValue(state).id;
  const cover = useValue(library).tracks.get(id ?? "")?.cover;
  useEffect(() => {
    if (!id) return;
    let live = true;
    const apply = (c: number[]) => live && document.documentElement.style.setProperty("--tint", c.join(" "));
    if (cover) invoke<number[] | null>("cover_color", { id }).then((c) => apply(c ?? tone(id)), () => apply(tone(id)));
    else apply(tone(id));
    return () => void (live = false);
  }, [id, cover]);
}

function useShortcuts() {
  useEffect(() => {
    const down = (e: KeyboardEvent) => {
      if (editing.get()) return; // o editor tem os próprios atalhos
      if (e.target instanceof HTMLInputElement) return;
      if (e.code === "Space") {
        e.preventDefault();
        if (!e.repeat) send({ cmd: "toggle" });
      } else if (e.ctrlKey && e.key === "ArrowRight") send({ cmd: "next" });
      else if (e.ctrlKey && e.key === "ArrowLeft") send({ cmd: "prev" });
      else if (e.ctrlKey && e.key.toLowerCase() === "l") showLyrics(lyricsAt.get() ? null : lastPlace());
      else if (e.key === "Escape" && lyricsAt.get() === "full") showLyrics(lastPlace());
      else if (e.ctrlKey && e.key.toLowerCase() === "z") void undo();
      else if (e.key === "F5" || (e.ctrlKey && e.key.toLowerCase() === "r")) {
        e.preventDefault(); // recarregaria a página
        void rescan();
      }
    };
    // o espaço num botão focado clicaria nele ao soltar a tecla
    const up = (e: KeyboardEvent) => {
      if (e.code === "Space" && !(e.target instanceof HTMLInputElement)) e.preventDefault();
    };
    const menu = (e: Event) => !(e.target instanceof HTMLInputElement) && e.preventDefault();
    addEventListener("keydown", down);
    addEventListener("keyup", up);
    addEventListener("contextmenu", menu);
    return () => {
      removeEventListener("keydown", down);
      removeEventListener("keyup", up);
      removeEventListener("contextmenu", menu);
    };
  }, []);
}

export function App() {
  const [saved, setView] = useSaved("view", "biblioteca");
  const [small, setSmall] = useSaved("small", false);
  const [panel, setPanel] = useSaved("panel", true);
  const lib = useValue(library);
  const message = useValue(toast);
  const openMenu = useValue(menu);
  const question = useValue(ask);
  const dragging = useValue(drag);
  const lyrics = useValue(lyricsAt);
  const searching = useValue(lyricsSearch);
  const edited = useValue(editing);
  const renaming = useValue(naming);
  const [page, setPage] = useState<Page | null>(null);
  const uncover = () => (lyrics === "center" || lyrics === "full") && showLyrics(null); // a letra está por cima da lista
  const go = (id: string) => {
    uncover();
    setPage(null);
    setView(id);
  };
  const view = !lib.ready || saved === FAVORITES || lib.playlists.some((p) => p.id === saved) ? saved : "biblioteca";
  useTint();
  useShortcuts();
  return (
    <div className="app" data-editing={edited ? "" : undefined} data-small={small || undefined} data-panel={panel || lyrics === "side" || undefined} data-lyrics={lyrics ?? undefined}
      data-dragging={dragging ? "" : undefined}>
      <Sidebar view={view} onView={go} small={small} onSmall={() => setSmall(!small)}
        page={page} onPage={(p) => (uncover(), setPage(p))} />
      {page === "settings" ? <Settings covered={lyrics === "center" || lyrics === "full"} />
        : page === "organize" ? <Organize covered={lyrics === "center" || lyrics === "full"} />
        : <TrackList key={view} view={view} onView={setView} covered={lyrics === "center" || lyrics === "full"} />}
      {panel && lyrics !== "side" && <NowPlaying />}
      {lyrics && <LyricsPanel place={lyrics} />}
      {edited && <Editor key={edited} id={edited} />}
      {!edited && <PlayerBar panel={panel && lyrics !== "side"} onPanel={() => (lyrics === "side" ? (showLyrics(null), setPanel(true)) : setPanel(!panel))} />}
      <div role="status" className="toast" data-show={message.text ? "" : undefined}>
        {message.text}{message.undo && <button onClick={() => (typeof message.undo === "function" ? (message.undo(), toast.set({ text: "" })) : void undo())}>Desfazer</button>}
      </div>
      {openMenu && <Menu at={openMenu} onClose={() => menu.set(null)} />}
      {searching && <LyricsSearch key={searching} id={searching} onClose={() => lyricsSearch.set(null)} />}
      {renaming && <EditName key={renaming.id} song={renaming} onClose={() => naming.set(null)} />}
      {question && <Prompt ask={question} onClose={() => ask.set(null)} />}
    </div>
  );
}
