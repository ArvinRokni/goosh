import 'dart:async';

import 'package:just_audio/just_audio.dart';

import '../server/session_server.dart';

/// Plays the session's current track locally on the host phone, following
/// the exact same [SessionServer] state that's broadcast to guests. Since
/// the host is the origin of that state there's no network round trip: a
/// [Timer] for the announced lead time (see [kPlayLeadMs]) is precise enough.
class HostPlayer {
  final AudioPlayer _player = AudioPlayer();
  Timer? _scheduled;
  String? _loadedPath;

  Future<void> applyState(SessionServer state) async {
    _scheduled?.cancel();
    _scheduled = null;

    final track = state.track;
    if (track == null) {
      await _player.stop();
      _loadedPath = null;
      return;
    }

    if (_loadedPath != track.file.path) {
      await _player.setFilePath(track.file.path);
      _loadedPath = track.file.path;
    }

    if (!state.isPlaying) {
      await _player.pause();
      await _player.seek(Duration(milliseconds: state.positionMsAsOf));
      return;
    }

    final delayMs =
        state.asOfServerTime - DateTime.now().millisecondsSinceEpoch;
    if (delayMs <= 0) {
      await _player.seek(Duration(milliseconds: state.positionMsAsOf - delayMs));
      await _player.play();
    } else {
      await _player.seek(Duration(milliseconds: state.positionMsAsOf));
      _scheduled = Timer(Duration(milliseconds: delayMs), () {
        _player.play();
      });
    }
  }

  Stream<Duration> get positionStream => _player.positionStream;
  Stream<Duration?> get durationStream => _player.durationStream;

  /// Fires whenever the current track finishes playing naturally, so the
  /// caller can advance the queue.
  Stream<void> get onCompleted => _player.processingStateStream
      .where((s) => s == ProcessingState.completed)
      .map((_) {});

  Future<void> dispose() async {
    _scheduled?.cancel();
    await _player.dispose();
  }
}
