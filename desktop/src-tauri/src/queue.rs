//! Fila de reprodução: ordem, aleatório, repetir e "tocar a seguir". Sem áudio, para testar.
//!
//! Diferenças para o app em Python (melhorias PLY-04 e PLY-07 da documentação): o aleatório
//! embaralha a fila inteira em vez de sortear, então nenhuma música repete antes de todas
//! tocarem e "Anterior" volta mesmo para a última ouvida.
use rand::seq::SliceRandom;
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Item {
    /// identifica a posição (a mesma música pode aparecer duas vezes na fila)
    pub key: u32,
    pub id: String,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)] // a ordem vale no banco: 0, 1, 2
#[serde(rename_all = "lowercase")]
pub enum Repeat {
    #[default]
    Off,
    All,
    One,
}

#[derive(Default)]
pub struct Queue {
    pub items: Vec<Item>,
    pub pos: usize,
    pub shuffle: bool,
    pub repeat: Repeat,
    /// ordem sem o aleatório (chaves)
    base: Vec<u32>,
    /// músicas de "tocar a seguir" ainda na frente da fila
    pending: usize,
    next_key: u32,
}

impl Queue {
    pub fn current(&self) -> Option<&Item> {
        self.items.get(self.pos)
    }

    fn make(&mut self, ids: Vec<String>) -> Vec<Item> {
        ids.into_iter()
            .map(|id| {
                self.next_key += 1;
                Item { key: self.next_key, id }
            })
            .collect()
    }

    pub fn set(&mut self, ids: Vec<String>, start: usize) {
        self.items = self.make(ids);
        self.base = self.items.iter().map(|i| i.key).collect();
        self.pos = start.min(self.items.len().saturating_sub(1));
        self.pending = 0;
        if self.shuffle {
            self.shuffle_around_current();
        }
    }

    fn shuffle_around_current(&mut self) {
        if self.items.is_empty() {
            return;
        }
        self.items.swap(0, self.pos);
        self.items[1..].shuffle(&mut rand::rng());
        self.pos = 0;
    }

    pub fn set_shuffle(&mut self, on: bool) {
        if on == self.shuffle {
            return;
        }
        self.shuffle = on;
        self.pending = 0;
        if on {
            self.shuffle_around_current();
        } else if let Some(key) = self.current().map(|i| i.key) {
            let place: std::collections::HashMap<u32, usize> = self.base.iter().enumerate().map(|(n, k)| (*k, n)).collect();
            self.items.sort_by_key(|i| place.get(&i.key).copied());
            self.pos = self.items.iter().position(|i| i.key == key).unwrap_or(0);
        }
    }

    /// A que toca quando esta acabar, sem mexer na fila. None: a fila termina aqui, ou a próxima volta
    /// ainda vai ser embaralhada.
    pub fn peek(&self) -> Option<&Item> {
        if self.repeat == Repeat::One {
            return self.current();
        }
        let wraps = self.repeat == Repeat::All && (!self.shuffle || self.items.len() == 1);
        self.items.get(self.pos + 1).or_else(|| self.items.first().filter(|_| wraps))
    }

    /// Avança. `auto` = a música acabou sozinha. false = a fila terminou.
    pub fn next(&mut self, auto: bool, skip_repeat_one: bool) -> bool {
        if self.items.is_empty() {
            return false;
        }
        if auto && !skip_repeat_one && self.repeat == Repeat::One {
            return true;
        }
        self.pending = self.pending.saturating_sub(1);
        if self.pos + 1 < self.items.len() {
            self.pos += 1;
            return true;
        }
        if auto && self.repeat != Repeat::All {
            return false;
        }
        if self.shuffle && self.items.len() > 1 {
            // nova volta, em outra ordem, sem repetir logo a que acabou de tocar
            let last = self.items[self.pos].key;
            self.items.shuffle(&mut rand::rng());
            if self.items[0].key == last {
                let end = self.items.len() - 1;
                self.items.swap(0, end);
            }
        }
        self.pos = 0;
        true
    }

    pub fn prev(&mut self) {
        self.pending = 0;
        if !self.items.is_empty() {
            self.pos = (self.pos + self.items.len() - 1) % self.items.len();
        }
    }

    /// Encaixa músicas depois da atual (e depois das que já foram encaixadas).
    pub fn play_next(&mut self, ids: Vec<String>) {
        let n = ids.len();
        let new = self.make(ids);
        let at = if self.items.is_empty() { 0 } else { self.pos + 1 + self.pending };
        let base_at = at
            .checked_sub(1)
            .and_then(|i| self.items.get(i))
            .and_then(|it| self.base.iter().position(|k| *k == it.key))
            .map_or(self.base.len(), |i| i + 1);
        self.base.splice(base_at..base_at, new.iter().map(|i| i.key));
        self.items.splice(at..at, new);
        self.pending += n;
    }

    /// Tira uma música que ainda vai tocar (a atual não sai).
    pub fn remove(&mut self, key: u32) {
        let Some(i) = self.items.iter().position(|it| it.key == key) else { return };
        if i == self.pos {
            return;
        }
        self.items.remove(i);
        self.base.retain(|k| *k != key);
        if i < self.pos {
            self.pos -= 1;
        } else if i <= self.pos + self.pending {
            self.pending -= 1;
        }
    }

    /// Músicas apagadas saem da fila. Devolve, se a atual saiu, se ainda há uma próxima: ela vira a atual.
    pub fn forget(&mut self, gone: &[String]) -> Option<bool> {
        let stays = |i: &Item| !gone.contains(&i.id);
        let lost = self.current().is_some_and(|i| !stays(i));
        let ahead = self.items.iter().skip(self.pos + 1).take(self.pending).filter(|i| stays(i)).count();
        let before = self.items.iter().take(self.pos).filter(|i| stays(i)).count();
        self.items.retain(stays);
        let left: Vec<u32> = self.items.iter().map(|i| i.key).collect();
        self.base.retain(|k| left.contains(k));
        (self.pos, self.pending) = (before, ahead);
        if !lost {
            return None;
        }
        self.pending = ahead.saturating_sub(1);
        let more = before < self.items.len();
        if !more {
            self.pos = 0;
        }
        Some(more)
    }

    pub fn jump(&mut self, key: u32) -> bool {
        let Some(i) = self.items.iter().position(|it| it.key == key) else { return false };
        self.pos = i;
        self.pending = 0;
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    fn q(n: usize, start: usize) -> Queue {
        let mut q = Queue::default();
        q.set((0..n).map(|i| i.to_string()).collect(), start);
        q
    }
    fn cur(q: &Queue) -> &str {
        &q.current().unwrap().id
    }

    #[test]
    fn fim_da_lista() {
        let mut a = q(3, 2);
        assert!(!a.next(true, false), "sozinha, para no fim");
        assert!(a.next(false, false), "pelo botão, volta ao começo");
        assert_eq!(cur(&a), "0");
        a.repeat = Repeat::One;
        assert!(a.next(true, false));
        assert_eq!(cur(&a), "0");
        a.next(false, false);
        assert_eq!(cur(&a), "1", "o botão avança mesmo repetindo a música");
        a.repeat = Repeat::All;
        a.pos = 2;
        assert!(a.next(true, false));
        assert_eq!(cur(&a), "0");
    }

    #[test]
    fn aleatorio_toca_todas_e_anterior_volta() {
        let mut a = q(50, 7);
        a.set_shuffle(true);
        assert_eq!(cur(&a), "7", "a atual continua tocando");
        let mut heard = vec![cur(&a).to_string()];
        while a.next(true, false) {
            heard.push(cur(&a).to_string());
        }
        assert_eq!(heard.iter().collect::<HashSet<_>>().len(), 50);
        a.prev();
        assert_eq!(cur(&a), heard[48]);
        a.set_shuffle(false);
        assert_eq!(cur(&a), heard[48]);
        assert!(a.items.iter().enumerate().all(|(i, it)| it.id == i.to_string()));
    }

    #[test]
    fn apagadas_saem_da_fila() {
        let ids = |s: &str| s.chars().map(String::from).collect::<Vec<_>>();
        let mut q = Queue::default();
        q.set(ids("abcde"), 2);
        q.play_next(ids("xy")); // ab[c]xyde
        assert_eq!((q.forget(&ids("ax")), cur(&q)), (None, "c"));
        q.play_next(ids("z")); // depois do y, que ainda é "a seguir"
        assert_eq!(q.items.iter().map(|i| i.id.as_str()).collect::<String>(), "bcyzde");
        assert_eq!((q.forget(&ids("c")), cur(&q)), (Some(true), "y"));
        q.next(false, false);
        q.next(false, false);
        q.next(false, false);
        assert_eq!((q.forget(&ids("e")), cur(&q)), (Some(false), "b"), "era a última: volta ao começo");
        assert_eq!(q.forget(&ids("byzd")), Some(false));
        assert!(q.current().is_none());
    }

    #[test]
    fn tocar_a_seguir_na_ordem_pedida() {
        let mut a = q(3, 0);
        a.play_next(vec!["x".into()]);
        a.play_next(vec!["y".into()]);
        let ids: Vec<_> = a.items.iter().map(|i| i.id.as_str()).collect();
        assert_eq!(ids, ["0", "x", "y", "1", "2"]);
        a.next(true, false);
        a.play_next(vec!["z".into()]);
        let ids: Vec<_> = a.items.iter().map(|i| i.id.as_str()).collect();
        assert_eq!(ids, ["0", "x", "y", "z", "1", "2"]);
        a.remove(a.items[0].key);
        assert_eq!(cur(&a), "x");
        a.remove(a.items[a.pos].key);
        assert_eq!(cur(&a), "x", "a atual não sai");
    }

    #[test]
    fn espiar_acerta_o_que_vem() {
        for (shuffle, repeat, n) in [(false, Repeat::Off, 4), (false, Repeat::All, 4), (true, Repeat::Off, 5), (true, Repeat::All, 5), (false, Repeat::One, 3), (true, Repeat::All, 1)] {
            let mut q = q(n, 0);
            q.repeat = repeat;
            q.set_shuffle(shuffle);
            for _ in 0..9 {
                let want = q.peek().cloned();
                let more = q.next(true, false);
                match want {
                    Some(w) => assert!(more && q.current() == Some(&w), "{shuffle} {repeat:?}"),
                    None => assert!(!more || shuffle, "só não sabe no fim, ou antes de embaralhar de novo"),
                }
            }
        }
        assert_eq!(Queue::default().peek(), None);
    }
}
