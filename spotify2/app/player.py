"""Player: tocar, pausar, avançar, voltar, aleatório, repetir, volume e progresso."""
import random
import time
from tkinter import messagebox

import pygame

from ..track import Track
from ..utils import fmt_time, norm

try:
    from mutagen import File as MutagenFile
except ImportError:  # duração/seek ficam limitados sem o mutagen
    MutagenFile = None


class PlayerMixin:
    """Reprodução de áudio com pygame.mixer."""

    def update_player_icons(self):
        self.shuffle_btn.active = self.shuffle_on
        self.shuffle_btn.draw()
        self.repeat_btn.active = self.repeat_mode > 0
        self.repeat_btn.name = "repeat1" if self.repeat_mode == 2 else "repeat"
        self.repeat_btn.draw()
        glyph = "❚❚" if self.state == "playing" else "▶"
        self.play_round.set_glyph(glyph)
        # o play verde é da lista aberta: só vira pause se for ela que está tocando
        here = self.state == "playing" and self.queue_view == self.current_view
        self.play_all_btn.set_glyph("❚❚" if here else "▶")
        if self.taskbar:
            self.taskbar.update_play(self.state == "playing")
        if self.hover_row:
            self.refresh_row(self.hover_row)

    def play_next(self):
        """Encaixa as músicas selecionadas logo depois da atual, sem mexer na playlist."""
        idx = self.selected_indices()
        if not idx:
            messagebox.showinfo("Tocar a seguir", "Selecione uma ou mais músicas primeiro.")
            return
        paths = [self.items[i].path for i in idx]
        if self.state == "stopped" or not (0 <= self.qi < len(self.queue)):
            self.queue, self.qi, self.next_pending = paths, 0, 0
            self.queue_view = self.current_view
            self.err_count = 0
            self.play_current()
            return
        at = self.qi + 1 + self.next_pending
        self.queue[at:at] = paths
        self.next_pending += len(paths)
        self.set_info(f"{len(paths)} música(s) vão tocar logo depois da atual.")

    def row_play_clicked(self, i):
        """Clique no ▶/❚❚ que aparece ao passar o mouse na linha."""
        now = time.monotonic()
        if now - self.last_play_click < 0.4:  # ignora duplo clique no botão
            return
        self.last_play_click = now
        if self.playing_path == norm(self.items[i].path) and self.state != "stopped":
            self.toggle_pause()
        else:
            self.play_from_view(i)

    def toggle_mute(self):
        if self.vol <= 0:
            self.vol, self.muted = 50.0, False
        else:
            self.muted = not self.muted
        pygame.mixer.music.set_volume(0 if self.muted else self.vol / 100)
        self.update_volume_ui()

    def update_volume_ui(self):
        shown = 0 if self.muted else self.vol
        self.vol_slider.set(shown / 100)
        self.vol_btn.name = "vol0" if shown <= 0 else ("vol1" if shown < 50 else "vol2")
        self.vol_btn.draw()
        self.vol_lbl.config(text=f"{int(round(shown))}%")

    def get_length(self, path):
        if path in self.len_cache:
            return self.len_cache[path]
        length = 0.0
        if MutagenFile:
            try:
                length = float(MutagenFile(path).info.length)
            except Exception:
                pass
        if length <= 0:  # sem mutagen: descobre a duração decodificando o arquivo
            try:
                snd = pygame.mixer.Sound(path)
                length = float(snd.get_length())
                del snd
            except Exception:
                pass
        self.len_cache[path] = length
        return length

    def on_double_click(self, e):
        row = self.tree.identify_row(e.y)
        if row and self.tree.identify_column(e.x) != "#1":
            self.play_from_view(int(row))

    def play_selected(self):
        sel = self.selected_indices()
        if sel:
            self.play_from_view(sel[0])

    def play_all(self):
        """Play verde: na lista que está tocando, pausa/retoma; em outra lista, toca ela."""
        if self.state != "stopped" and self.queue_view == self.current_view:
            self.toggle_pause()
            return
        sel = self.selected_indices()
        vis = self.visible_indices()
        if vis:
            self.play_from_view(sel[0] if sel else vis[0])

    def play_from_view(self, index):
        vis = self.visible_indices()
        if not vis:
            return
        if index not in vis:
            index = vis[0]
        self.queue = [self.items[i].path for i in vis]
        self.qi = vis.index(index)
        self.queue_view = self.current_view
        self.next_pending = 0
        self.err_count = 0
        self.play_current()

    def play_current(self, start=0.0):
        if not 0 <= self.qi < len(self.queue):
            return
        path = self.queue[self.qi]
        try:
            pygame.mixer.music.load(path)
            self.length = self.get_length(path)
            try:
                pygame.mixer.music.play(start=start)
            except pygame.error:
                pygame.mixer.music.play()
                start = 0.0
            self.t0 = time.monotonic() - start
        except Exception:
            self.err_count += 1
            if self.err_count > len(self.queue):
                self.stop()
                messagebox.showerror("Player", "Não foi possível tocar os arquivos desta lista.")
                return
            self.next_track(auto=True, skip=True)
            return
        self.err_count = 0
        self.state = "playing"
        self.playing_path = norm(path)
        t = Track(path)
        self.np_title.config(text=t.song)
        self.np_artist.config(text=t.artist)
        self.tot_lbl.config(text=fmt_time(self.length) if self.length else "--:--")
        self.update_player_icons()
        self.mark_playing()
        self.auto_lyrics(path)  # busca automática de letra (se estiver ativada)

    def toggle_pause(self):
        if self.state == "playing":
            self.pause_pos = self.current_pos()
            pygame.mixer.music.pause()
            self.state = "paused"
        elif self.state == "paused":
            pygame.mixer.music.unpause()
            self.t0 = time.monotonic() - self.pause_pos
            self.state = "playing"
        else:
            sel = self.selected_indices()
            vis = self.visible_indices()
            if vis:
                self.play_from_view(sel[0] if sel else vis[0])
            return
        self.update_player_icons()

    def stop(self):
        try:
            pygame.mixer.music.stop()
        except Exception:
            pass
        self.state = "stopped"
        self.pause_pos = 0.0
        self.playing_path = None
        self.prog.set(0)
        self.cur_lbl.config(text="0:00")
        self.tot_lbl.config(text="0:00")
        self.np_title.config(text="Nada tocando")
        self.np_artist.config(text="")
        self.update_player_icons()
        self.mark_playing()

    def next_track(self, auto=False, skip=False):
        n = len(self.queue)
        if n == 0:
            return
        if auto and not skip and self.repeat_mode == 2:
            pass  # repete a mesma
        elif self.next_pending > 0:  # "tocar a seguir" tem prioridade
            self.next_pending -= 1
            self.qi += 1
        elif self.shuffle_on and n > 1:
            new = self.qi
            while new == self.qi:
                new = random.randrange(n)
            self.qi = new
        else:
            self.qi += 1
            if self.qi >= n:
                if self.repeat_mode == 1 or not auto:
                    self.qi = 0
                else:
                    self.stop()
                    return
        self.play_current()

    def prev_track(self):
        if not self.queue:
            return
        if self.state != "stopped" and self.current_pos() > 3:
            self.play_current()
            return
        self.next_pending = 0
        self.qi = (self.qi - 1) % len(self.queue)
        self.play_current()

    def toggle_shuffle(self):
        self.shuffle_on = not self.shuffle_on
        self.update_player_icons()

    def cycle_repeat(self):
        self.repeat_mode = (self.repeat_mode + 1) % 3
        self.update_player_icons()

    def set_volume(self, v):
        self.vol = max(0.0, min(100.0, v))
        self.muted = False
        pygame.mixer.music.set_volume(self.vol / 100)
        self.update_volume_ui()

    def current_pos(self):
        """Posição atual em segundos, medida por um relógio próprio
        (não depende do get_pos do pygame, que é pouco confiável)."""
        if self.state == "playing":
            pos = time.monotonic() - self.t0
        elif self.state == "paused":
            pos = self.pause_pos
        else:
            return 0.0
        return min(pos, self.length) if self.length > 0 else max(0.0, pos)

    def on_seek_release(self, frac):
        if self.state == "stopped" or self.length <= 0:
            return
        sec = frac * self.length
        was_paused = self.state == "paused"
        try:
            pygame.mixer.music.play(start=sec)
            self.t0 = time.monotonic() - sec
            if was_paused:
                pygame.mixer.music.pause()
                self.pause_pos = sec
            self.cur_lbl.config(text=fmt_time(sec))
        except pygame.error:
            pass

    def tick(self):
        try:
            self.tick_n += 1
            if self.tick_n % 40 == 0 and self.state != "stopped":
                self.save_config()  # salva a posição a cada ~10 s
            if self.state == "playing":
                pos = self.current_pos()
                if not pygame.mixer.music.get_busy() and pos > 1.0:
                    self.next_track(auto=True)
                elif not self.prog.dragging:
                    self.cur_lbl.config(text=fmt_time(pos))
                    if self.length > 0:
                        self.prog.set(pos / self.length)
        except Exception as e:
            print("Erro no player:", e)
        finally:
            self.after(250, self.tick)
