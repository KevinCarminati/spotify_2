import 'dart:ui' show PlatformDispatcher;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app.dart';
import 'core/log.dart';
import 'core/player.dart';
import 'core/repo.dart';
import 'core/screen.dart';
import 'ui/connect.dart';
import 'ui/shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Log.init();
  Log.write('app aberto');
  FlutterError.onError = (d) {
    Log.write('erro na interface', d.exception, d.stack);
    FlutterError.presentError(d);
  };
  PlatformDispatcher.instance.onError = (e, st) {
    Log.write('erro não tratado', e, st);
    return true;
  };
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: Colors.black,
  ));
  repo = await Repo.open();
  player = await AudioService.init(
    builder: () => PlayerHandler(repo),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'local.spotify2.celular.audio',
      androidNotificationChannelName: 'Música tocando',
      androidNotificationIcon: 'drawable/ic_stat_logo',
      // tocando: a notificação fica fixa (serviço em primeiro plano); em pausa dá para
      // arrastar para o lado, o que encerra o player (onNotificationDeleted → stop).
      // Com "ongoing" ligado ela nunca saía, nem em pausa.
      androidNotificationOngoing: false,
      androidStopForegroundOnPause: true,
    ),
  );
  repo.onErased = player.forget;
  repo.onSynced = player.refresh;
  repo.syncing.addListener(() => keepScreenOn(repo.syncing.busy));
  // volta para a música e o tempo onde parou (em pausa)
  final s = repo.phoneSession;
  if (s != null && !s.isEmpty) await player.restore(s);
  runApp(const SpotifyApp());
}

class SpotifyApp extends StatelessWidget {
  const SpotifyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Spotify 2',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: ListenableBuilder(
        listenable: repo,
        builder: (context, _) => repo.ready ? const Shell() : const ConnectScreen(),
      ),
    );
  }
}
