"""Páginas HTML do servidor: login e um player simples, para testar pelo navegador do
celular antes do app em Flutter. Tudo num arquivo só, sem bibliotecas externas.
Textos vindos do banco (títulos, letras) entram sempre por textContent (nunca innerHTML)."""

_STYLE = """
:root { --bg:#121212; --panel:#181818; --pill:#2a2a2a; --fg:#fff; --sub:#b3b3b3;
        --accent:#1db954; --past:#5a5a5a; }
* { box-sizing:border-box; }
html, body { margin:0; background:var(--bg); color:var(--fg);
  font-family:"Segoe UI", Roboto, system-ui, sans-serif; -webkit-tap-highlight-color:transparent; }
button { font:inherit; color:inherit; background:var(--pill); border:0; border-radius:999px;
  padding:10px 16px; cursor:pointer; }
button.accent { background:var(--accent); color:#000; font-weight:600; }
input, select { font:inherit; color:var(--fg); background:var(--pill); border:0;
  border-radius:8px; padding:10px 12px; }
"""

LOGIN_HTML = """<!doctype html>
<html lang="pt-BR"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="theme-color" content="#121212">
<title>Spotify 2 · Entrar</title>
<style>""" + _STYLE + """
main { max-width:360px; margin:18vh auto 0; padding:0 16px; }
h1 { color:var(--accent); font-size:26px; margin:0 0 6px; }
p { color:var(--sub); margin:0 0 20px; font-size:14px; line-height:1.4; }
input { width:100%; margin-bottom:12px; }
button { width:100%; }
.erro { color:#ff6b6b; min-height:20px; font-size:14px; }
</style></head><body><main>
<h1>Spotify 2</h1>
<p>Digite a senha de acesso. Ela aparece no app do PC, em Configurações › Celular.</p>
<form method="post" action="/login">
<input name="token" type="password" autocomplete="current-password" placeholder="Senha de acesso" autofocus required>
<div class="erro">{{erro}}</div>
<button class="accent" type="submit">Entrar</button>
</form></main></body></html>"""

PLAYER_HTML = """<!doctype html>
<html lang="pt-BR"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#121212">
<title>Spotify 2</title>
<style>""" + _STYLE + """
header { position:sticky; top:0; z-index:2; background:var(--bg); padding:12px 16px 8px; }
.top { display:flex; align-items:center; gap:10px; }
.top h1 { color:var(--accent); font-size:20px; margin:0; flex:1; }
.top a { color:var(--sub); font-size:13px; text-decoration:none; }
.filters { display:flex; gap:8px; margin-top:10px; }
.filters select { flex:0 0 42%; min-width:0; }
.filters input { flex:1; min-width:0; }
#count { color:var(--sub); font-size:12px; margin-top:6px; }
ol { list-style:none; margin:0; padding:0 8px 180px; }
li { display:flex; align-items:center; gap:12px; padding:10px 8px; border-radius:6px; }
li:active { background:var(--panel); }
li .n { width:28px; text-align:right; color:var(--sub); font-size:13px; flex:none; }
li .info { flex:1; min-width:0; }
li .t, li .a { white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
li .a, li .d { color:var(--sub); font-size:13px; }
li.playing .t, li.playing .n { color:var(--accent); }
li.missing { opacity:.4; }
footer { position:fixed; left:0; right:0; bottom:0; z-index:3; background:#000;
  padding:10px 16px calc(12px + env(safe-area-inset-bottom)); }
.now { display:flex; align-items:center; gap:10px; }
.now .info { flex:1; min-width:0; }
#np-t { font-weight:600; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
#np-a { color:var(--sub); font-size:13px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
.bar { display:flex; align-items:center; gap:8px; font-size:12px; color:var(--sub); margin:8px 0 4px; }
.bar input { flex:1; padding:0; accent-color:var(--accent); background:none; }
.ctl { display:flex; justify-content:center; align-items:center; gap:14px; }
.ctl button { width:48px; height:48px; padding:0; font-size:18px; }
.ctl #play { width:58px; height:58px; background:#fff; color:#000; font-size:22px; }
#lyr-btn.on { color:var(--accent); }
#lyrics { position:fixed; inset:0 0 auto 0; bottom:170px; z-index:2; background:var(--bg);
  overflow-y:auto; padding:30vh 22px 40vh; display:none; scroll-behavior:smooth; }
#lyrics.open { display:block; }
#lyrics p { margin:0 0 18px; font-size:22px; font-weight:700; color:var(--sub); transition:color .25s; }
#lyrics p.past { color:var(--past); }
#lyrics p.cur { color:var(--fg); }
#lyrics p small { display:block; font-size:16px; font-weight:400; opacity:.75; margin-top:4px; }
#lyrics .msg { color:var(--sub); font-size:16px; font-weight:400; }
</style></head><body>
<header>
  <div class="top"><h1>Spotify 2</h1><a href="/sair">Sair</a></div>
  <div class="filters">
    <select id="lists" aria-label="Lista"></select>
    <input id="q" type="search" placeholder="Buscar" aria-label="Buscar">
  </div>
  <div id="count"></div>
</header>
<ol id="rows"></ol>
<div id="lyrics" aria-live="polite"></div>
<footer>
  <div class="now"><div class="info"><div id="np-t">Nada tocando</div><div id="np-a"></div></div></div>
  <div class="bar"><span id="cur">0:00</span>
    <input id="seek" type="range" min="0" max="1000" value="0" aria-label="Posição">
    <span id="tot">0:00</span></div>
  <div class="ctl">
    <button id="lyr-btn" aria-label="Letra">♪</button>
    <button id="prev" aria-label="Anterior">⏮</button>
    <button id="play" aria-label="Tocar ou pausar">▶</button>
    <button id="next" aria-label="Próxima">⏭</button>
    <button id="shuf" aria-label="Aleatório">⤮</button>
  </div>
</footer>
<audio id="audio" preload="auto"></audio>
<script>
"use strict";
const $ = (id) => document.getElementById(id);
const audio = $("audio");
let tracks = {}, lists = [], view = [], queue = [], qi = -1, shuffle = false;
let lyr = null, lyrTr = null, lyrIdx = -1, seeking = false;

const fmt = (s) => { s = Math.max(0, Math.floor(s || 0)); return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0"); };
async function api(path) {
  const r = await fetch(path, { credentials: "same-origin" });
  if (r.status === 401) { location.href = "/login"; throw new Error("login"); }
  if (!r.ok) throw new Error(path + ": " + r.status);
  return r.json();
}
function el(tag, cls, text) { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; }

async function load() {
  const [t, lib, pl] = await Promise.all([api("/api/tracks"), api("/api/library"), api("/api/playlists")]);
  tracks = Object.fromEntries(t.tracks.map((x) => [x.id, x]));
  lists = [{ id: "lib", name: "Biblioteca", tracks: lib.tracks }];
  for (const p of pl.playlists) lists.push({ id: p.id, name: p.kind === "favorites" ? "♥ Favoritas" : p.name, tracks: p.tracks });
  const sel = $("lists"); sel.textContent = "";
  for (const l of lists) { const o = el("option", null, l.name + " (" + l.tracks.length + ")"); o.value = l.id; sel.append(o); }
  sel.value = localStorage.getItem("s2-list") || "lib";
  if (!lists.some((l) => l.id === sel.value)) sel.value = "lib";
  showList();
}
function showList() {
  const l = lists.find((x) => x.id === $("lists").value) || lists[0];
  try { localStorage.setItem("s2-list", l.id); } catch (e) {}
  view = l.tracks.filter((id) => tracks[id]);
  render();
}
function render() {
  const q = $("q").value.trim().toLowerCase();
  const ol = $("rows"); ol.textContent = "";
  let shown = 0;
  view.forEach((id, i) => {
    const t = tracks[id];
    if (q && !(t.title + " " + t.artist).toLowerCase().includes(q)) return;
    shown++;
    const li = el("li", (t.missing ? "missing " : "") + (queue[qi] === id ? "playing" : ""));
    li.dataset.id = id;
    const info = el("div", "info"); info.append(el("div", "t", t.title), el("div", "a", t.artist || "—"));
    li.append(el("span", "n", String(i + 1)), info, el("span", "d", t.duration ? fmt(t.duration) : ""));
    li.onclick = () => { if (!t.missing) { queue = view.filter((x) => !tracks[x].missing); playAt(queue.indexOf(id)); } };
    ol.append(li);
  });
  $("count").textContent = (q ? shown + " de " : "") + view.length + " músicas";
}
function markPlaying() {
  for (const li of document.querySelectorAll("#rows li")) li.classList.toggle("playing", li.dataset.id === queue[qi]);
}

function playAt(i) {
  if (i < 0 || i >= queue.length) return;
  qi = i; const t = tracks[queue[qi]];
  audio.src = "/api/tracks/" + encodeURIComponent(t.id) + "/audio";
  audio.play().catch(() => {});
  $("np-t").textContent = t.title; $("np-a").textContent = t.artist;
  document.title = t.title + " · Spotify 2";
  if ("mediaSession" in navigator) navigator.mediaSession.metadata = new MediaMetadata({ title: t.title, artist: t.artist, album: "Spotify 2" });
  markPlaying(); loadLyrics();
}
function next(auto) {
  if (!queue.length) return;
  if (shuffle) return playAt(Math.floor(Math.random() * queue.length));
  if (qi + 1 < queue.length) playAt(qi + 1); else if (!auto) playAt(0);
}
function prev() { if (audio.currentTime > 3) audio.currentTime = 0; else playAt(Math.max(0, qi - 1)); }

audio.addEventListener("play", () => { $("play").textContent = "❚❚"; });
audio.addEventListener("pause", () => { $("play").textContent = "▶"; });
audio.addEventListener("ended", () => next(true));
audio.addEventListener("error", () => { if (qi >= 0) { $("np-a").textContent = "Não foi possível tocar esta música"; } });
audio.addEventListener("timeupdate", () => {
  if (!seeking && audio.duration) $("seek").value = Math.round(audio.currentTime / audio.duration * 1000);
  $("cur").textContent = fmt(audio.currentTime); $("tot").textContent = fmt(audio.duration);
  syncLyrics();
});
$("seek").addEventListener("input", () => { seeking = true; $("cur").textContent = fmt($("seek").value / 1000 * (audio.duration || 0)); });
$("seek").addEventListener("change", () => { if (audio.duration) audio.currentTime = $("seek").value / 1000 * audio.duration; seeking = false; });
$("play").onclick = () => { if (qi < 0) { queue = view.filter((x) => !tracks[x].missing); playAt(0); } else if (audio.paused) audio.play(); else audio.pause(); };
$("next").onclick = () => next(false);
$("prev").onclick = prev;
$("shuf").onclick = () => { shuffle = !shuffle; $("shuf").style.color = shuffle ? "var(--accent)" : ""; };
$("lists").onchange = showList;
$("q").oninput = render;
if ("mediaSession" in navigator) {
  navigator.mediaSession.setActionHandler("play", () => audio.play());
  navigator.mediaSession.setActionHandler("pause", () => audio.pause());
  navigator.mediaSession.setActionHandler("nexttrack", () => next(false));
  navigator.mediaSession.setActionHandler("previoustrack", prev);
}

// ---------------------------------------------------------------- letra
$("lyr-btn").onclick = () => {
  const open = $("lyrics").classList.toggle("open");
  $("lyr-btn").classList.toggle("on", open);
  lyrIdx = -1; syncLyrics();
};
async function loadLyrics() {
  const box = $("lyrics"); box.textContent = ""; lyr = null; lyrTr = null; lyrIdx = -1;
  const t = tracks[queue[qi]];
  if (!t.lyrics) { box.append(el("p", "msg", "Esta música não tem letra.")); return; }
  try { lyr = await api("/api/tracks/" + encodeURIComponent(t.id) + "/lyrics"); }
  catch (e) { box.append(el("p", "msg", "Não foi possível carregar a letra.")); return; }
  const langs = Object.keys(lyr.translations || {});
  if (langs.length) lyrTr = lyr.translations[langs.includes("pt") ? "pt" : langs[0]].lines;
  lyr.lines.forEach((ln, i) => {
    const p = el("p", null, ln.text || (lyr.synced ? "♪" : ""));
    if (lyrTr && lyrTr[i]) p.append(el("small", null, lyrTr[i]));
    if (lyr.synced) p.onclick = () => { audio.currentTime = Math.max(0, ln.t - lyr.offset); };
    box.append(p);
  });
  syncLyrics();
}
function syncLyrics() {
  if (!lyr || !lyr.synced || !$("lyrics").classList.contains("open")) return;
  const pos = audio.currentTime + lyr.offset;
  let i = -1;
  for (let k = 0; k < lyr.lines.length && lyr.lines[k].t <= pos; k++) i = k;
  if (i === lyrIdx) return;
  lyrIdx = i;
  const ps = $("lyrics").querySelectorAll("p");
  ps.forEach((p, k) => { p.classList.toggle("past", k < i); p.classList.toggle("cur", k === i); });
  if (ps[i]) ps[i].scrollIntoView({ block: "center" });
}

load().catch((e) => { if (e.message !== "login") $("count").textContent = "Erro ao carregar: " + e.message; });
</script></body></html>"""
