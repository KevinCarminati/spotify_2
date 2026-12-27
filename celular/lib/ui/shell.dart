import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app.dart';
import 'add_music.dart';
import 'nav.dart';
import 'player_screen.dart';
import 'tabs.dart';

/// Tela principal: três abas (cada uma com a sua pilha de telas), mini player e barra de abas.
class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  int _tab = 0;
  final _navs = List.generate(3, (_) => GlobalKey<NavigatorState>());
  StreamSubscription<String>? _errSub;
  Timer? _retry;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    setTabPusher((route) {
      selection.value = null;
      Navigator.of(context).popUntil((r) => r.isFirst); // fecha o player e as janelas
      _navs[_tab].currentState?.push(route);
    });
    _errSub = player.errors.stream.listen((m) {
      if (mounted) toast(context, m);
    });
    // sem conexão: tenta de novo a cada 30 s enquanto o app está aberto
    // pasta vigiada: procura músicas novas ao abrir o app (sem pedir permissão aqui)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) scanFolder(context, quiet: true);
    });
    _retry = Timer.periodic(const Duration(seconds: 30), (_) {
      if (repo.connected && !repo.online && !repo.loading) repo.refresh(playing: player.current.value?.id);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    setTabPusher(null);
    _errSub?.cancel();
    _retry?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // voltando ao app: atualiza se estava sem conexão ou se faz mais de 2 min
    final last = repo.syncedAt ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (!repo.online || now - last > 120) repo.refresh(playing: player.current.value?.id);
  }

  void _select(int i) {
    selection.value = null;
    if (i == _tab) {
      _navs[i].currentState?.popUntil((r) => r.isFirst); // tocar na aba atual volta ao início dela
    } else {
      setState(() => _tab = i);
    }
  }

  Widget _tabNav(int i, Widget root) => Navigator(
        key: _navs[i],
        onGenerateRoute: (s) => MaterialPageRoute(settings: s, builder: (_) => root),
      );

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (selection.value != null) {
          selection.value = null;
          return;
        }
        final nav = _navs[_tab].currentState;
        if (nav != null && nav.canPop()) {
          await nav.maybePop(); // a tela pode querer guardar algo antes (mudando a ordem)
        } else if (_tab != 0) {
          setState(() => _tab = 0);
        } else {
          // no início da primeira aba: fecha a tela (a música continua tocando no serviço de
          // áudio, com os controles na notificação)
          await SystemNavigator.pop();
        }
      },
      child: Scaffold(
        body: IndexedStack(index: _tab, children: [
          _tabNav(0, const HomeTab()),
          _tabNav(1, const SearchTab()),
          _tabNav(2, const LibraryTab()),
        ]),
        bottomNavigationBar: Material(
          color: const Color(0xFF0E0E0E),
          child: SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const SizedBox(height: 4),
              ValueListenableBuilder<Selection?>(
                valueListenable: selection,
                builder: (context, sel, _) => sel == null ? const MiniPlayer() : SelectionBar(sel: sel),
              ),
              NavigationBarTheme(
                data: NavigationBarThemeData(
                  backgroundColor: Colors.transparent,
                  indicatorColor: Colors.transparent,
                  height: 60,
                  labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
                      fontSize: 11, color: s.contains(WidgetState.selected) ? C.accent : C.sub)),
                  iconTheme: WidgetStateProperty.resolveWith(
                      (s) => IconThemeData(size: 26, color: s.contains(WidgetState.selected) ? C.accent : C.sub)),
                ),
                child: NavigationBar(
                  selectedIndex: _tab,
                  onDestinationSelected: _select,
                  elevation: 0,
                  surfaceTintColor: Colors.transparent,
                  destinations: const [
                    NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home_filled), label: 'Início'),
                    NavigationDestination(icon: Icon(Icons.search), selectedIcon: Icon(Icons.manage_search), label: 'Buscar'),
                    NavigationDestination(
                        icon: Icon(Icons.library_music_outlined), selectedIcon: Icon(Icons.library_music), label: 'Biblioteca'),
                  ],
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
