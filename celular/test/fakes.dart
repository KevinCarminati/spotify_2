// Simulações usadas pelos testes: pasta de dados, player de áudio e sessão de áudio.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class FakePaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  final String dir;
  FakePaths(this.dir);
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

class FakeAudio extends JustAudioPlatform with MockPlatformInterfaceMixin {
  FakePlayer? last;
  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async => last = FakePlayer(request.id);
  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest request) async => DisposePlayerResponse();
  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(DisposeAllPlayersRequest request) async => DisposeAllPlayersResponse();
}

/// "Toca" qualquer arquivo, sem som, com 3 minutos.
class FakePlayer extends AudioPlayerPlatform {
  FakePlayer(super.id);
  final _events = StreamController<PlaybackEventMessage>.broadcast();
  var _pos = Duration.zero;
  var volume = 1.0;
  var equalizer = false;
  final gains = <double>[0, 0, 0, 0, 0, 0]; // um aparelho com seis faixas, diferentes das do app
  static const centers = [31.0, 125.0, 500.0, 2000.0, 8000.0, 16000.0];
  var _index = 0, count = 0; // lugar na lista do tocador, e quantas há nela
  static const total = Duration(minutes: 3);

  void _emit(ProcessingStateMessage s) => _events.add(PlaybackEventMessage(
      processingState: s, updateTime: DateTime.now(), updatePosition: _pos, bufferedPosition: total, duration: total,
      icyMetadata: null, currentIndex: _index, androidAudioSessionId: null));

  /// A música chegou ao fim: emenda na próxima da lista, se houver.
  void finish() {
    if (_index + 1 < count) {
      _index++;
      _pos = Duration.zero;
      return _emit(ProcessingStateMessage.ready);
    }
    _pos = total;
    _emit(ProcessingStateMessage.completed);
  }

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;
  @override
  Future<LoadResponse> load(LoadRequest r) async {
    _pos = r.initialPosition ?? Duration.zero;
    _index = 0;
    count = (r.audioSourceMessage as ConcatenatingAudioSourceMessage).children.length;
    _emit(ProcessingStateMessage.ready);
    return LoadResponse(duration: total);
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(ConcatenatingInsertAllRequest r) async {
    count += r.children.length;
    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(ConcatenatingRemoveRangeRequest r) async {
    if (r.startIndex <= _index) throw StateError('tirou a que está tocando');
    count -= r.endIndex - r.startIndex;
    return ConcatenatingRemoveRangeResponse();
  }

  @override
  Future<PlayResponse> play(PlayRequest r) async => PlayResponse();
  @override
  Future<PauseResponse> pause(PauseRequest r) async => PauseResponse();
  @override
  Future<SeekResponse> seek(SeekRequest r) async {
    _pos = r.position ?? Duration.zero;
    _emit(ProcessingStateMessage.ready);
    return SeekResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest r) async {
    volume = r.volume;
    return SetVolumeResponse();
  }
  @override
  Future<AudioEffectSetEnabledResponse> audioEffectSetEnabled(AudioEffectSetEnabledRequest r) async {
    equalizer = r.enabled;
    return AudioEffectSetEnabledResponse();
  }

  @override
  Future<AndroidEqualizerGetParametersResponse> androidEqualizerGetParameters(AndroidEqualizerGetParametersRequest r) async =>
      AndroidEqualizerGetParametersResponse(
          parameters: AndroidEqualizerParametersMessage(minDecibels: -10, maxDecibels: 10, bands: [
        for (final (i, hz) in centers.indexed)
          AndroidEqualizerBandMessage(index: i, lowerFrequency: hz * 0.7, upperFrequency: hz * 1.4, centerFrequency: hz, gain: gains[i]),
      ]));
  @override
  Future<AndroidEqualizerBandSetGainResponse> androidEqualizerBandSetGain(AndroidEqualizerBandSetGainRequest r) async {
    gains[r.bandIndex] = r.gain;
    return AndroidEqualizerBandSetGainResponse();
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest r) async => SetSpeedResponse();
  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest r) async => SetPitchResponse();
  @override
  Future<SetSkipSilenceResponse> setSkipSilence(SetSkipSilenceRequest r) async => SetSkipSilenceResponse();
  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest r) async => SetLoopModeResponse();
  @override
  Future<SetShuffleModeResponse> setShuffleMode(SetShuffleModeRequest r) async => SetShuffleModeResponse();
  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(SetShuffleOrderRequest r) async => SetShuffleOrderResponse();
  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(SetAndroidAudioAttributesRequest r) async =>
      SetAndroidAudioAttributesResponse();
  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse> setAutomaticallyWaitsToMinimizeStalling(
          SetAutomaticallyWaitsToMinimizeStallingRequest r) async =>
      SetAutomaticallyWaitsToMinimizeStallingResponse();
  @override
  Future<DisposeResponse> dispose(DisposeRequest r) async => DisposeResponse();
}

FakeAudio fakeAudio() {
  final audio = FakeAudio();
  JustAudioPlatform.instance = audio;
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in ['com.ryanheise.audio_session', 'com.ryanheise.android_audio_manager', 'flutter.baseflow.com/permissions/methods']) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (_) async => null);
  }
  return audio;
}

Map<String, dynamic> song(String id, String artist, String title, {bool lyrics = false, bool cover = false, double duration = 180}) =>
    {'id': id, 'title': title, 'artist': artist, 'ext': 'mp3', 'size': 10, 'duration': duration, 'lyrics': lyrics, 'cover': cover};
