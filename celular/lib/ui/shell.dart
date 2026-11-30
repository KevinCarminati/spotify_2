import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app.dart';
import 'add_music.dart';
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
        final nav = _navs[_tab].currentState;
        if (nav != null && nav.canPop()) {
          nav.pop();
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
        bottomNavigationBar: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x00121212), Color(0xEE000000), Colors.black],
              stops: [0, 0.35, 1],
            ),
          ),
          child: SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const MiniPlayer(),
              NavigationBarTheme(
                data: NavigationBarThemeData(
                  backgroundColor: Colors.transparent,
                  indicatorColor: Colors.transparent,
                  height: 60,
                  labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
                      fontSize: 11, color: s.contains(WidgetState.selected) ? C.fg : C.sub)),
                  iconTheme: WidgetStateProperty.resolveWith(
                      (s) => IconThemeData(size: 26, color: s.contains(WidgetState.selected) ? C.fg : C.sub)),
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
                        icon: Icon(Icons.library_music_outlined), selectedIcon: Icon(Icons.library_music), label: 'Sua biblioteca'),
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
