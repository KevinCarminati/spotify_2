import 'package:flutter/material.dart';

import '../app.dart';
import '../core/lrclib.dart';
import '../core/models.dart';

/// Abre a busca de letra para [t]. Devolve true se guardou uma letra.
Future<bool> openLyricsSearch(BuildContext context, Track t) async {
  final ok = await Navigator.of(context, rootNavigator: true)
      .push<bool>(MaterialPageRoute(builder: (_) => LyricsSearchScreen(track: t)));
  return ok == true;
}

/// Busca a letra no LRCLIB (pelo próprio celular, sem o PC). A escolhida fica guardada no
/// celular e vai para o PC na sincronização.
class LyricsSearchScreen extends StatefulWidget {
  final Track track;
  const LyricsSearchScreen({super.key, required this.track});
  @override
  State<LyricsSearchScreen> createState() => _LyricsSearchScreenState();
}

class _LyricsSearchScreenState extends State<LyricsSearchScreen> {
  late final TextEditingController _q;
  List<LrcResult>? _results;
  String? _error;
  bool _busy = false;
  bool _firstSearch = true;

  double get _length => widget.track.duration ?? 0;

  @override
  void initState() {
    super.initState();
    final t = widget.track;
    _q = TextEditingController(text: [if (t.artist.isNotEmpty) t.artist, t.title].join(' '));
    _search();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final text = _q.text.trim();
    if (text.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final t = widget.track;
      // a primeira busca usa título + artista (mais precisa); depois, o texto digitado
      var res = _firstSearch && t.title.isNotEmpty
          ? await searchLyrics(track: t.title, artist: t.artist)
          : await searchLyrics(query: text);
      if (_firstSearch && res.isEmpty) res = await searchLyrics(query: text);
      _firstSearch = false;
      if (!mounted) return;
      setState(() => _results = rank(res, _length));
    } on LyricsSearchError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _open(LrcResult r) async {
    final use = await Navigator.of(context).push<bool>(
        MaterialPageRoute(builder: (_) => _Preview(result: r, track: widget.track, match: durationMatch(r, _length))));
    if (use != true || !mounted) return;
    final had = (repo.tracks[widget.track.id] ?? widget.track).lyrics;
    final undo = await repo.saveFoundLyrics(widget.track, toLrc(r));
    if (!mounted) return;
    toast(context, had ? 'Letra trocada.' : 'Letra guardada.', undo: undo);
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final res = _results;
    return Scaffold(
      appBar: AppBar(title: Text(widget.track.lyrics ? 'Trocar a letra' : 'Buscar letra', style: const TextStyle(fontSize: 20))),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: TextField(
            controller: _q,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _search(),
            decoration: InputDecoration(
              hintText: 'Artista e nome da música',
              filled: true,
              fillColor: C.card,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
              prefixIcon: const Icon(Icons.search),
              suffixIcon: IconButton(icon: const Icon(Icons.arrow_forward), onPressed: _busy ? null : _search),
            ),
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Text('Letras do LRCLIB, um banco de letras aberto. ✓ = a duração bate com a da música.',
              style: TextStyle(color: C.sub, fontSize: 12.5)),
        ),
        if (_busy) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: _error != null
              ? _Message(_error!)
              : res == null
                  ? const SizedBox.shrink()
                  : res.isEmpty
                      ? const _Message('Nenhuma letra encontrada. Tente escrever de outro jeito '
                          '(só o nome da música, por exemplo).')
                      : ListView.builder(
                          itemCount: res.length,
                          itemBuilder: (context, i) => _ResultTile(
                            result: res[i],
                            match: durationMatch(res[i], _length),
                            onTap: res[i].hasLyrics ? () => _open(res[i]) : null,
                          ),
                        ),
        ),
      ]),
    );
  }
}

class _Message extends StatelessWidget {
  final String text;
  const _Message(this.text);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(24),
        child: Text(text, textAlign: TextAlign.center, style: const TextStyle(color: C.sub, height: 1.4)),
      );
}

String _dur(double s) => s > 0 ? fmtTime(Duration(milliseconds: (s * 1000).round())) : '--:--';

class _ResultTile extends StatelessWidget {
  final LrcResult result;
  final bool match;
  final VoidCallback? onTap;
  const _ResultTile({required this.result, required this.match, this.onTap});

  @override
  Widget build(BuildContext context) {
    final r = result;
    final sub = [r.artist, if (r.album.isNotEmpty) r.album].join(' · ');
    return ListTile(
      enabled: onTap != null,
      onTap: onTap,
      leading: SizedBox(
        width: 28,
        child: Center(
          child: match
              ? const Icon(Icons.check_circle, color: C.accent, size: 22)
              : Icon(r.synced != null ? Icons.lyrics_outlined : Icons.notes, color: C.dim, size: 22),
        ),
      ),
      title: Text(r.track, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text('$sub\n${r.kind} · ${_dur(r.duration)}',
          maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.sub)),
      isThreeLine: true,
    );
  }
}

/// Prévia da letra escolhida, com "Usar esta letra".
class _Preview extends StatelessWidget {
  final LrcResult result;
  final Track track;
  final bool match;
  const _Preview({required this.result, required this.track, required this.match});

  @override
  Widget build(BuildContext context) {
    final lyr = parseLrc(result.synced ?? result.plain ?? '');
    final lines = lyr?.lines ?? const <LyricLine>[];
    return Scaffold(
      appBar: AppBar(title: Text(result.track, style: const TextStyle(fontSize: 18))),
      body: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            '${result.artist}${result.album.isNotEmpty ? ' · ${result.album}' : ''}\n'
            '${result.synced != null ? 'Sincronizada (acompanha a música)' : 'Só o texto (sem tempos)'} · '
            '${_dur(result.duration)}${match ? ' · duração igual à da música' : (track.duration ?? 0) > 0 ? ' · a música tem ${_dur(track.duration!)}' : ''}',
            style: const TextStyle(color: C.sub, height: 1.4),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            itemCount: lines.length,
            itemBuilder: (context, i) {
              final l = lines[i];
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (lyr!.synced)
                    SizedBox(
                      width: 48,
                      child: Text(fmtTime(Duration(milliseconds: (l.t * 1000).round())),
                          style: const TextStyle(color: C.dim, fontSize: 12.5, height: 1.6)),
                    ),
                  Expanded(
                    child: Text(l.text.isEmpty ? (lyr.synced ? '♪' : '') : l.text,
                        style: const TextStyle(fontSize: 16, height: 1.35)),
                  ),
                ]),
              );
            },
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (track.lyrics)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                      repo.phoneOnly
                          ? 'Esta letra toma o lugar da atual.'
                          : 'Esta letra toma o lugar da atual aqui e, ao sincronizar, no PC, inclusive se você a editou à mão. Lá, a antiga vai para a Lixeira.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: C.sub, fontSize: 13)),
                ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: C.accent,
                  foregroundColor: C.ink,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: const StadiumBorder(),
                  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Usar esta letra'),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}
