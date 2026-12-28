import { invoke } from "@tauri-apps/api/core";
import { useEffect, useRef, useState } from "react";
import { Albums, EditAlbum, FindAlbums, Loose, useAlbums } from "./Albums";
import { tone } from "./Art";
import { autoOf, useAutos } from "./autos";
import { Home, usePlaces } from "./Home";
import { MiniPlayer } from "./Mini";
import { NowPlaying } from "./NowPlaying";
import { PlayerBar } from "./PlayerBar";
import { Retro } from "./Retro";
import { Search } from "./Search";
import { Settings } from "./Settings";
import { Sidebar, type Page } from "./Sidebar";
import { Menu } from "./Menu";
import { Prompt } from "./Prompt";
import { Editor } from "./Editor";
import { EditName } from "./EditName";
import { LyricsPanel } from "./Lyrics";
import { LyricsSearch } from "./LyricsSearch";
import { Organize } from "./Organize";
import { Pair, SyncDialog, watchPhone } from "./Phone";
import {
  ask, defining, drag, editing, FAVORITES, lastPlace, library, lyricsAt, lyricsSearch, menu, mini, naming, over, overKey, pairing, rescan, retro, searching, send, showLyrics, showMini, state, syncing, toast, undo, usePart, useValue,
} from "./store";
import { Sound } from "./Sound";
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
  const id = usePart(state, (s) => s.id);
  const track = useValue(library).tracks.get(id ?? "");
  const cover = track && (track.art ?? track.cover);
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
      else if (e.ctrlKey && e.key.toLowerCase() === "m") !e.repeat && state.get().id && void showMini(!mini.get());
      else if (mini.get()) return void ((e.key === "F5" || e.ctrlKey) && e.preventDefault()); // o resto é do app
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
  const lyricsFor = useValue(lyricsSearch);
  const edited = useValue(editing);
  const renaming = useValue(naming);
  const connecting = useValue(pairing);
  const sync = useValue(syncing);
  const away = useValue(mini);
  const year = useValue(retro);
  useEffect(watchPhone, []);
  const [page, setPage] = useState<Page | null>("home");
  const above = useValue(over);
  const album = useValue(defining);
  const behind = lyrics === "center" || lyrics === "full"; // a letra está por cima da lista
  const covered = behind || above.length > 0;
  const uncover = () => {
    if (behind) showLyrics(null);
    if (above.length) over.set([]);
  };
  const go = (id: string) => {
    uncover();
    setPage(null);
    setView(id);
  };
  const open = (p: Page) => {
    uncover();
    setPage(p);
    if (p === "search") searching.set({ ...searching.get(), focus: searching.get().focus + 1 });
  };
  const live = useRef(open);
  live.current = open;
  useEffect(() => {
    const find = (e: KeyboardEvent) => {
      if (!e.ctrlKey || e.key.toLowerCase() !== "k") return;
      e.preventDefault();
      if (!mini.get() && !editing.get() && !document.querySelector("dialog[open]")) live.current("search");
    };
    addEventListener("keydown", find);
    return () => removeEventListener("keydown", find);
  }, []);
  const view = !lib.ready || saved === FAVORITES || autoOf(saved) || lib.playlists.some((p) => p.id === saved) ? saved : "biblioteca";
  useTint();
  useAutos();
  useAlbums();
  usePlaces();
  useShortcuts();
  // com o mini player aberto, o app fica parado por trás, do mesmo tamanho: na volta, nada saiu do lugar
  return <>
    {away && <MiniPlayer pin={away.pin} />}
    <div className="app" inert={!!away} data-away={away ? "" : undefined} style={away ? { width: away.width, height: away.height } : undefined} data-editing={edited ? "" : undefined} data-small={small || undefined} data-panel={panel || lyrics === "side" || undefined} data-lyrics={lyrics ?? undefined}
      data-dragging={dragging ? "" : undefined}>
      <Sidebar view={above.length ? "" : view} onView={go} small={small} onSmall={() => setSmall(!small)}
        page={above.length && page !== "albums" ? null : page} onPage={open} />
      {page === "home" ? <Home covered={covered} onView={go} onSound={() => open("sound")} />
        : page === "settings" ? <Settings covered={covered} />
        : page === "search" ? <Search covered={covered} onView={go} />
        : page === "sound" ? <Sound covered={covered} onView={go} />
        : page === "albums" ? <Albums covered={covered} />
        : page === "organize" ? <Organize covered={covered} />
        : <TrackList key={view} view={view} onView={go} covered={covered} />}
      {above.map((o, i) => {
        const under = behind || i < above.length - 1;
        const key = `${i} ${overKey(o)}`;
        return "loose" in o ? <Loose key={key} covered={under} /> : "find" in o ? <FindAlbums key={key} covered={under} /> : <TrackList key={key} {...o} view={overKey(o)} onView={go} covered={under} />;
      })}
      {panel && lyrics !== "side" && <NowPlaying />}
      {lyrics && <LyricsPanel place={lyrics} />}
      {edited && <Editor key={edited} id={edited} />}
      {!edited && <PlayerBar panel={panel && lyrics !== "side"} onPanel={() => (lyrics === "side" ? (showLyrics(null), setPanel(true)) : setPanel(!panel))} />}
      <div role="status" className="toast" data-show={message.text ? "" : undefined}>
        {message.text}{message.undo && <button onClick={() => (typeof message.undo === "function" ? (message.undo(), toast.set({ text: "" })) : void undo())}>Desfazer</button>}
      </div>
      {openMenu && <Menu at={openMenu} onClose={() => menu.set(null)} />}
      {lyricsFor && <LyricsSearch key={lyricsFor} id={lyricsFor} onClose={() => lyricsSearch.set(null)} />}
      {renaming && <EditName key={renaming.id} song={renaming} onClose={() => naming.set(null)} />}
      {album && <EditAlbum at={album} onClose={() => defining.set(null)} />}
      {connecting && <Pair onClose={() => pairing.set(false)} />}
      {sync && <SyncDialog step={sync} />}
      {year && <Retro year={year} />}
      {question && <Prompt ask={question} onClose={() => ask.set(null)} />}
    </div>
  </>;
}
