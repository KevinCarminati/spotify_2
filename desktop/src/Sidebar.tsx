import { AudioLines, Disc3, FilePlus2, Flame, Heart, History, House, Library, PanelLeft, Pencil, Play, Plus, Search, Settings, Smartphone, Sparkles, Trash2, WandSparkles } from "lucide-react";
import type { MouseEvent, ReactNode } from "react";
import { searchNote } from "./Albums";
import { Art } from "./Art";
import { autos, KINDS } from "./autos";
import type { Item } from "./Menu";
import { SyncButton } from "./Phone";
import {
  addFiles, albumSearch, askNewList, askRename, deleteList, drag, FAVORITES, library, menu, phoneOrder, plural, send, state, usePart, usePhoneOrder, useValue, type Playlist,
} from "./store";

export type Page = "home" | "search" | "albums" | "sound" | "organize" | "settings";
type Props = { view: string; onView: (id: string) => void; small: boolean; onSmall: () => void; page: Page | null; onPage: (p: Page) => void };

/** O que dá para fazer com uma playlist (botão direito e o "⋯" do cabeçalho). */
export function listActions(p: Playlist): Item[] {
  const all = library.get().tracks;
  const ids = p.tracks.filter((id) => all.get(id)?.missing === false);
  const items: Item[] = [
    { label: "Tocar", icon: Play, off: !ids.length, run: () => send({ cmd: "play", ids, start: 0, view: p.id }) },
    { label: "Adicionar arquivos…", icon: FilePlus2, run: () => void addFiles(p.id) },
  ];
  const order = phoneOrder(p);
  if (order) items.push({ label: "Usar a ordem do celular", icon: Smartphone, run: () => void usePhoneOrder(p, order) });
  if (!p.favorites)
    items.push("---", { label: "Renomear…", icon: Pencil, run: () => askRename(p.id) },
      { label: "Excluir playlist", icon: Trash2, danger: true, run: () => void deleteList(p.id) });
  return items;
}

export function Sidebar({ view, onView, small, onSmall, page, onPage }: Props) {
  const { order, playlists, tracks } = useValue(library);
  const s = { playing: usePart(state, (s) => s.playing), view: usePart(state, (s) => s.view) };
  const over = useValue(drag)?.over;
  const auto = useValue(autos);
  const finding = searchNote(useValue(albumSearch));
  const row = (id: string, name: string, count: number, art: ReactNode, p?: Playlist) => (
    <li key={id}>
      <button className="list" aria-current={view === id && !page ? "page" : undefined} title={small ? name : undefined}
        data-list={id === "biblioteca" || id.startsWith("auto:") ? undefined : id} data-over={over === id ? "" : undefined}
        data-playing={s.playing && s.view === id ? "" : undefined} onClick={() => onView(id)}
        onContextMenu={(e: MouseEvent) => p && menu.set({ x: e.clientX, y: e.clientY, items: listActions(p) })}>
        <span className="thumb">{art}</span>
        <span className="names"><strong>{name}</strong><span>{count < 0 ? "" : plural(count)}</span></span>
      </button>
    </li>
  );
  const icons = { top: Flame, new: Sparkles, old: History };
  const user = playlists.filter((p) => !p.favorites);
  const heart = <span className="tile red"><Heart size={20} fill="currentColor" /></span>;
  return (
    <nav className="panel sidebar" aria-label="Sua biblioteca">
      <header>
        <button className="icon" title={small ? "Expandir a biblioteca" : "Recolher a biblioteca"} onClick={onSmall}>
          <PanelLeft size={20} />
        </button>
        <h2>Sua biblioteca</h2>
        <button className="icon add" title="Nova playlist" onClick={() => askNewList([], onView)}><Plus size={20} /></button>
      </header>
      <button className="gear find" aria-current={page === "home" ? "page" : undefined} title={small ? "Início" : undefined} onClick={() => onPage("home")}>
        <House size={20} /><span>Início</span>
      </button>
      <button className="gear find" aria-current={page === "search" ? "page" : undefined} title={small ? "Buscar (Ctrl+K)" : "Ctrl+K"} onClick={() => onPage("search")}>
        <Search size={20} /><span>Buscar</span>
      </button>
      <button className="gear find" aria-current={page === "albums" ? "page" : undefined} title={small ? "Álbuns" : undefined} onClick={() => onPage("albums")}>
        <Disc3 size={20} /><span>Álbuns{finding && <small>{finding}</small>}</span>
      </button>
      <button className="gear find" aria-current={page === "sound" ? "page" : undefined} title={small ? "Seu som" : undefined} onClick={() => onPage("sound")}>
        <AudioLines size={20} /><span>Seu som</span>
      </button>
      <ul>
        {row("biblioteca", "Todas as músicas", order.length, <span className="tile accent"><Library size={20} /></span>)}
        {(() => {
          const p = playlists.find((p) => p.favorites);
          return row(FAVORITES, "Favoritas", p?.tracks.length ?? 0, heart, p);
        })()}
        <li className="caption" aria-hidden>Automáticas</li>
        {KINDS.map(({ kind, name }) => {
          const Icon = icons[kind];
          return row(`auto:${kind}`, name, auto?.[kind].ids.length ?? -1, <span className={`tile auto-${kind}`}><Icon size={20} /></span>);
        })}
        {user.length > 0 && <li className="caption" aria-hidden>Playlists</li>}
        {user.map((p) =>
          row(p.id, p.name, p.tracks.length,
            <Art track={p.tracks.map((id) => tracks.get(id)).find((t) => t?.cover) ?? tracks.get(p.tracks[0])} />, p))}
      </ul>
      <SyncButton small={small} />
      {([["organize", "Organizar", WandSparkles], ["settings", "Configurações", Settings]] as const).map(([id, name, Icon]) => (
        <button key={id} className="gear" aria-current={page === id ? "page" : undefined} title={small ? name : undefined} onClick={() => onPage(id)}>
          <Icon size={20} /><span>{name}</span>
        </button>
      ))}
    </nav>
  );
}
