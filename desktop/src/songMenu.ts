import { invoke } from "@tauri-apps/api/core";
import { Disc3, Heart, HeartOff, ListEnd, ListMinus, ListMusic, ListPlus, Pencil, Play, Plus, Trash2 } from "lucide-react";
import type { Item } from "./Menu";
import { addTo, ask, askNewList, defining, erase, FAVORITES, favorite, library, naming, notify, plural, removeFrom, send, type Track } from "./store";

export const editName = ({ id, artist, title }: Track) => naming.set({ id, artist, title });

/** Menu do botão direito das músicas. `view`: a lista em que elas estão; `extra`: o que só vale nela. */
export function songMenu(tracks: Track[], play: () => void, view?: string, extra: Item[] = []): Item[] {
  const { playlists } = library.get();
  const ids = tracks.map((t) => t.id);
  const ok = tracks.filter((t) => !t.missing).map((t) => t.id);
  const favs = new Set(playlists.find((p) => p.favorites)?.tracks);
  const liked = ids.every((id) => favs.has(id));
  const lists = playlists.filter((p) => !p.favorites && p.id !== view);
  const items: Item[] = [
    { label: "Tocar", icon: Play, off: !ok.length, run: play },
    { label: "Tocar a seguir", icon: ListEnd, off: !ok.length, run: () => {
      send({ cmd: "playNext", ids: ok });
      notify(`${plural(ok.length)} na fila, depois da atual.`);
    } },
    "---",
    { label: liked ? "Tirar das favoritas" : "Favoritar", icon: liked ? HeartOff : Heart, run: () => favorite(ids, !liked) },
    { label: "Adicionar à playlist", icon: ListPlus, items: [
      { label: "Nova playlist…", icon: Plus, run: () => askNewList(ids) },
      ...(lists.length ? ["---" as const] : []),
      ...lists.map((p) => ({ label: p.name, icon: ListMusic, run: () => void addTo(p.id, ids) })),
    ] },
  ];
  if (view && view !== FAVORITES && playlists.some((p) => p.id === view))
    items.push({ label: "Tirar desta playlist", icon: ListMinus, run: () => void removeFrom(view, ids) });
  if (ids.length === 1) items.push({ label: "Editar nome…", icon: Pencil, off: tracks[0].missing, run: () => editName(tracks[0]) });
  items.push({ label: "Definir álbum…", icon: Disc3, run: () => defining.set({ tracks }) });
  items.push(...extra, "---", { label: "Apagar dos dois lados…", icon: Trash2, danger: true, run: () => void askErase(tracks) });
  return items;
}

async function askErase(tracks: Track[]) {
  const all = [...new Map(tracks.map((t) => [t.id, t])).values()];
  const one = all.length === 1;
  const ids = all.map((t) => t.id);
  const lost = all.filter((t) => t.missing).length;
  const lists = library.get().playlists.filter((p) => p.tracks.some((id) => ids.includes(id))).map((p) => (p.favorites ? "Favoritas" : p.name));
  // muitas de uma vez: não vale a pena ler a letra de cada uma só para a pergunta
  const read = (id: string) => invoke<{ lines?: unknown }>("lyrics_of", { id }).then((l) => !!l.lines, () => true);
  const lyrics = all.length > 100 ? null : (await Promise.all(ids.map(read))).filter(Boolean).length;
  const text = [
    one ? `“${all[0].title}”${all[0].artist && `, de ${all[0].artist}`}.` : `${plural(all.length)}.`,
    lists.length && `${one ? "Sai" : "Saem"} de ${new Intl.ListFormat("pt-BR").format(lists)}.`,
    lost && (one ? "O arquivo não foi encontrado no PC: ela sai das listas e do celular."
      : `${lost} ${lost === 1 ? "não foi encontrada no PC e só sai" : "não foram encontradas no PC e só saem"} das listas e do celular.`),
    lyrics === null ? "Se houver letras, elas vão junto." : lyrics > 0 && (one ? "A letra vai junto." : `${lyrics === 1 ? "Uma delas tem letra, que vai" : `${lyrics} têm letra, que vai`} junto.`),
    lost < all.length && `No PC, dá para recuperar pela Lixeira do Windows, mas ${one ? "ela não volta" : "elas não voltam"} para as playlists.`,
  ];
  ask.set({
    title: "Apagar do PC e do celular?", text: text.filter(Boolean).join("\n"), value: "", action: "Apagar", danger: true,
    done: () => erase(ids),
  });
}
