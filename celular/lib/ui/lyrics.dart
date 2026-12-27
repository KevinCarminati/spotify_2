import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../app.dart';
import '../core/models.dart';
import 'lyrics_search.dart';
import 'player_screen.dart';
import 'widgets.dart';

/// Idioma da tradução: código, '' = nenhuma, null = ainda não escolhido (português se houver).
final ValueNotifier<String?> translation = ValueNotifier(
    repo.prefs.getString('letra.idioma') ?? (repo.prefs.getBool('letra.traducao') == false ? '' : null));

void _setTranslation(String v) {
  translation.value = v;
  repo.prefs.setString('letra.idioma', v);
}

String? pickLanguage(Lyrics l) {
  final want = translation.value;
  if (want != null) return l.translations.containsKey(want) ? want : null;
  return l.translations.containsKey('pt') ? 'pt' : l.translations.keys.firstOrNull;
}

/// Letra em tela cheia, acompanhando a música que estiver tocando.
class LyricsScreen extends StatelessWidget {
  const LyricsScreen({super.key});

  @override
  Widget build(BuildContext context) => OverScreen(
        title: (_, t) => Column(children: [
          Text(t.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          Text(t.artistLabel, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: Colors.white70)),
        ]),
        action: (context, t) => t.lyrics
            ? IconButton(tooltip: 'Opções da letra', icon: const Icon(Icons.more_vert), onPressed: () => _menu(context, t))
            : const SizedBox(width: 48),
        body: (context, t) => Column(children: [
          Expanded(child: _Body(key: ValueKey(t.id), track: t)),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 8, 6),
            child: Row(children: [Expanded(child: ProgressLine(track: t)), const SizedBox(width: 8), const PlayButton()]),
          ),
        ]),
      );

  Future<void> _menu(BuildContext context, Track t) async {
    final l = repo.cache.lyricsNow(t);
    final langs = l?.translations ?? const <String, LyricTranslation>{};
    final cur = l == null ? null : pickLanguage(l);
    final v = await sheet<String>(
        context,
        (c) => [
              const SheetTitle('Letra'),
              ListTile(
                  leading: const Icon(Icons.manage_search), title: const Text('Trocar a letra'), onTap: () => Navigator.pop(c, 'trocar')),
              if (repo.lyricsReplaced(t.id))
                ListTile(
                    leading: const Icon(Icons.undo), title: const Text('Voltar à letra do PC'), onTap: () => Navigator.pop(c, 'voltar')),
              if (langs.isNotEmpty)
                ListTile(
                    leading: const Icon(Icons.translate),
                    title: Text('Tradução: ${cur == null ? 'nenhuma' : langs[cur]!.name}'),
                    onTap: () => Navigator.pop(c, 'idioma')),
              if (l?.synced ?? false) _ShiftRow(track: t),
            ]);
    if (!context.mounted) return;
    switch (v) {
      case 'trocar':
        await openLyricsSearch(context, t);
      case 'voltar':
        await repo.usePcLyrics(t.id);
        if (context.mounted) toast(context, 'Voltou a letra do PC.');
      case 'idioma':
        final lang = await choose<String>(
            context, 'Tradução', [('', 'Nenhuma'), for (final e in langs.entries) (e.key, e.value.name)], cur ?? '');
        if (lang != null) _setTranslation(lang);
    }
  }
}

/// "Tempo da letra": adianta ou atrasa a letra inteira.
class _ShiftRow extends StatelessWidget {
  final Track track;
  const _ShiftRow({required this.track});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: repo,
        builder: (context, _) {
          final v = repo.lyricsShift(track.id);
          final text = v == 0 ? 'no tempo original' : '${v.abs().toStringAsFixed(1).replaceAll('.', ',')} s ${v > 0 ? 'antes' : 'depois'}';
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.schedule, color: C.sub),
                const SizedBox(width: 16),
                Expanded(child: Text('Letra $text', style: const TextStyle(fontSize: 16))),
              ]),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                Pill('Atrasar 0,5 s', onTap: () => repo.setLyricsShift(track.id, v - 0.5)),
                Pill('Adiantar 0,5 s', onTap: () => repo.setLyricsShift(track.id, v + 0.5)),
                if (v != 0) Pill('Zerar', onTap: () => repo.setLyricsShift(track.id, 0)),
              ]),
            ]),
          );
        },
      );
}

class _Body extends StatefulWidget {
  final Track track;
  const _Body({super.key, required this.track});
  @override
  State<_Body> createState() => _BodyState();
}

class _BodyState extends State<_Body> {
  Lyrics? _lyr;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    repo.addListener(_reload); // a letra pode ter sido trocada
    _load();
  }

  @override
  void dispose() {
    repo.removeListener(_reload);
    super.dispose();
  }

  Track get _track => repo.tracks[widget.track.id] ?? widget.track;

  void _reload() {
    if (!mounted) return;
    final now = repo.cache.lyricsNow(_track);
    if (now != null && !identical(now, _lyr) || (now == null && !_track.lyrics && _lyr != null)) setState(() => _lyr = now);
    if (now == null && _track.lyrics && !_loading) _load();
  }

  Future<void> _load() async {
    // a guardada no celular aparece na hora; a do PC atualiza por trás
    _lyr = repo.cache.lyricsNow(_track);
    _loading = _lyr == null && _track.lyrics;
    final l = await repo.cache.lyrics(repo.online ? repo.api : null, _track);
    if (!mounted) return;
    setState(() {
      _lyr = l ?? _lyr;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = _lyr;
    if (l != null) {
      return ListenableBuilder(
        listenable: Listenable.merge([translation, repo]),
        builder: (context, _) => LyricsView(lyrics: l, language: pickLanguage(l), shift: repo.lyricsShift(widget.track.id)),
      );
    }
    if (_loading) return const Center(child: Text('Carregando…', style: TextStyle(color: Colors.white70)));
    final has = _track.lyrics; // tem no PC, mas não deu para ler
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(has ? 'Não foi possível carregar a letra.' : 'Esta música ainda não tem letra.',
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
          const SizedBox(height: 18),
          if (!has)
            FilledButton(onPressed: () => openLyricsSearch(context, _track), child: const Text('Buscar letra'))
          else
            FilledButton(
                onPressed: () => setState(() => unawaited(_load())), child: const Text('Tentar de novo')),
        ]),
      ),
    );
  }
}

/// Frases da letra: a atual em destaque e perto do meio. Rolar com o dedo solta a letra; o
/// botão volta a acompanhar.
class LyricsView extends StatefulWidget {
  final Lyrics lyrics;
  final String? language;
  final double shift;
  const LyricsView({super.key, required this.lyrics, this.language, this.shift = 0});

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  final _scroll = ScrollController();
  late List<GlobalKey> _keys;
  late final Stream<Duration> _pos = positionStream();
  int _cur = -2;
  bool _free = false;

  @override
  void initState() {
    super.initState();
    _keys = List.generate(widget.lyrics.lines.length, (_) => GlobalKey());
  }

  @override
  void didUpdateWidget(LyricsView old) {
    super.didUpdateWidget(old);
    if (!identical(old.lyrics, widget.lyrics)) {
      _keys = List.generate(widget.lyrics.lines.length, (_) => GlobalKey());
      _cur = -2;
      _free = false;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _follow(int i, {bool force = false}) {
    if (i == _cur && !force) return;
    _cur = i;
    if (_free) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = i < 0 ? null : _keys[i].currentContext?.findRenderObject();
      if (target == null) {
        _scroll.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
        return;
      }
      _scroll.position.ensureVisible(target, alignment: 0.4, duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.lyrics;
    final tr = l.translations[widget.language];
    return Stack(children: [
      StreamBuilder<Duration>(
        stream: _pos,
        builder: (context, snap) {
          final cur = l.lineAt((snap.data ?? Duration.zero).inMilliseconds / 1000 + widget.shift);
          if (l.synced) _follow(cur);
          return NotificationListener<UserScrollNotification>(
            onNotification: (n) {
              if (l.synced && !_free && n.direction != ScrollDirection.idle) setState(() => _free = true);
              return false;
            },
            child: SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(24, 14, 24, 260),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (!l.synced)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text('Letra sem tempos: não acompanha a música.', style: TextStyle(color: Colors.white70, fontSize: 13)),
                  ),
                for (var i = 0; i < l.lines.length; i++) _line(i, l, tr, cur),
              ]),
            ),
          );
        },
      ),
      if (_free)
        Positioned(
          bottom: 14,
          left: 0,
          right: 0,
          child: Center(
            child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: const Color(0xFF141414)),
              onPressed: () => setState(() {
                _free = false;
                _follow(_cur, force: true);
              }),
              child: const Text('Voltar à frase atual'),
            ),
          ),
        ),
    ]);
  }

  Widget _line(int i, Lyrics l, LyricTranslation? tr, int cur) {
    final ln = l.lines[i];
    final color = Colors.white.withValues(alpha: !l.synced ? 0.85 : i == cur ? 1 : i < cur ? 0.35 : 0.55);
    final under = tr != null && i < tr.lines.length ? tr.lines[i] : null;
    return InkWell(
      key: _keys[i],
      onTap: l.synced
          ? () {
              setState(() => _free = false);
              player.seek(Duration(milliseconds: ((ln.t - l.offset - widget.shift) * 1000).round().clamp(0, 1 << 31)));
            }
          : null,
      child: SizedBox(
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(ln.text.isEmpty ? (l.synced ? '♪' : '') : ln.text,
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: color, height: 1.25)),
            if (under != null && under.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(under, style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w500, color: color.withValues(alpha: color.a * 0.88))),
              ),
          ]),
        ),
      ),
    );
  }
}
