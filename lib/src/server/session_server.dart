import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:shelf/shelf.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../audio/session_track.dart';
import 'guest.dart';

/// How far in the future a "play"/resume instant is announced, giving guests
/// time to receive the message and schedule playback precisely instead of
/// reacting after the fact.
const int kPlayLeadMs = 400;

/// Holds the shared playback session — a queue of tracks, one of which is
/// "current" and played in lockstep by the host and every connected guest —
/// and exposes it both as a shelf [Handler] (static guest page + audio bytes
/// + control WebSocket) and as a plain Dart object the host UI/player can
/// observe.
class SessionServer {
  SessionServer({this.onStateChanged, this.onGuestsChanged});

  final void Function(SessionServer state)? onStateChanged;
  final void Function(List<Guest> guests)? onGuestsChanged;

  final List<SessionTrack> queue = [];
  int currentIndex = -1;
  bool isPlaying = false;
  int positionMsAsOf = 0;
  int asOfServerTime = _nowMs();

  final List<WebSocketChannel> _clients = [];
  final Map<WebSocketChannel, Guest> _guests = {};
  int _guestCounter = 0;
  final Map<String, String> _assetCache = {};
  final Map<String, Uint8List> _binaryCache = {};

  List<Guest> get guests => List.unmodifiable(_guests.values);

  static const _fontFiles = {
    'Vazirmatn-Regular.woff2',
    'Vazirmatn-Medium.woff2',
    'Vazirmatn-Bold.woff2',
  };

  static int _nowMs() => DateTime.now().millisecondsSinceEpoch;

  SessionTrack? get track =>
      (currentIndex >= 0 && currentIndex < queue.length) ? queue[currentIndex] : null;

  /// Position within the track "right now", extrapolated from the last
  /// known (positionMsAsOf, asOfServerTime) checkpoint.
  int get currentPositionMs =>
      isPlaying ? positionMsAsOf + (_nowMs() - asOfServerTime) : positionMsAsOf;

  void addTracks(List<SessionTrack> tracks) {
    if (tracks.isEmpty) return;
    final wasEmpty = queue.isEmpty;
    queue.addAll(tracks);
    if (wasEmpty) {
      currentIndex = 0;
      positionMsAsOf = 0;
      asOfServerTime = _nowMs();
      isPlaying = false;
    }
    _publish();
  }

  void removeAt(int index) {
    if (index < 0 || index >= queue.length) return;
    final wasCurrent = index == currentIndex;
    queue.removeAt(index);

    if (queue.isEmpty) {
      currentIndex = -1;
      isPlaying = false;
      positionMsAsOf = 0;
      asOfServerTime = _nowMs();
    } else if (wasCurrent) {
      if (currentIndex >= queue.length) currentIndex = queue.length - 1;
      positionMsAsOf = 0;
      asOfServerTime = isPlaying ? _nowMs() + kPlayLeadMs : _nowMs();
    } else if (index < currentIndex) {
      currentIndex -= 1;
    }
    _publish();
  }

  void reorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= queue.length) return;
    if (newIndex < 0 || newIndex >= queue.length) return;
    final moved = queue.removeAt(oldIndex);
    queue.insert(newIndex, moved);

    if (currentIndex == oldIndex) {
      currentIndex = newIndex;
    } else if (oldIndex < currentIndex && newIndex >= currentIndex) {
      currentIndex -= 1;
    } else if (oldIndex > currentIndex && newIndex <= currentIndex) {
      currentIndex += 1;
    }
    _publish();
  }

  void playAt(int index) {
    if (index < 0 || index >= queue.length) return;
    currentIndex = index;
    positionMsAsOf = 0;
    asOfServerTime = _nowMs() + kPlayLeadMs;
    isPlaying = true;
    _publish();
  }

  void next() {
    if (queue.isEmpty) return;
    if (currentIndex + 1 < queue.length) {
      currentIndex += 1;
      positionMsAsOf = 0;
      asOfServerTime = isPlaying ? _nowMs() + kPlayLeadMs : _nowMs();
    } else {
      // End of queue: stop, leave the last track loaded.
      isPlaying = false;
      positionMsAsOf = 0;
      asOfServerTime = _nowMs();
    }
    _publish();
  }

  void previous() {
    if (queue.isEmpty) return;
    if (currentIndex > 0) currentIndex -= 1;
    positionMsAsOf = 0;
    asOfServerTime = isPlaying ? _nowMs() + kPlayLeadMs : _nowMs();
    _publish();
  }

  void play() {
    if (track == null) return;
    positionMsAsOf = currentPositionMs;
    asOfServerTime = _nowMs() + kPlayLeadMs;
    isPlaying = true;
    _publish();
  }

  void pause() {
    positionMsAsOf = currentPositionMs;
    asOfServerTime = _nowMs();
    isPlaying = false;
    _publish();
  }

  void seek(int positionMs) {
    positionMsAsOf = positionMs;
    asOfServerTime = isPlaying ? _nowMs() + kPlayLeadMs : _nowMs();
    _publish();
  }

  void _publish() {
    onStateChanged?.call(this);
    _broadcast();
  }

  Map<String, dynamic> toStateMessage() => {
        'type': 'state',
        'track': track == null
            ? null
            : {
                'id': track!.id,
                'url': '/audio/${track!.id}',
                'title': track!.title,
              },
        'isPlaying': isPlaying,
        'positionMs': positionMsAsOf,
        'asOfServerTime': asOfServerTime,
      };

  void _broadcast() {
    final msg = jsonEncode(toStateMessage());
    for (final c in _clients) {
      c.sink.add(msg);
    }
  }

  void _handleGuestConnected(WebSocketChannel channel, String? protocol) {
    _clients.add(channel);
    _guestCounter += 1;
    _guests[channel] = Guest(id: '$_guestCounter', name: 'مهمان $_guestCounter');
    onGuestsChanged?.call(guests);
    channel.sink.add(jsonEncode(toStateMessage()));

    channel.stream.listen(
      (data) {
        final Map<String, dynamic> msg = jsonDecode(data as String);
        if (msg['type'] == 'ping') {
          channel.sink.add(jsonEncode({
            'type': 'pong',
            'clientTime': msg['clientTime'],
            'serverTime': _nowMs(),
          }));
        } else if (msg['type'] == 'listening') {
          final current = _guests[channel];
          if (current != null) {
            _guests[channel] = current.copyWith(listening: true);
            onGuestsChanged?.call(guests);
          }
        }
      },
      onDone: () => _removeClient(channel),
      onError: (_) => _removeClient(channel),
      cancelOnError: true,
    );
  }

  void _removeClient(WebSocketChannel channel) {
    _clients.remove(channel);
    _guests.remove(channel);
    onGuestsChanged?.call(guests);
  }

  /// Must be called once, before [handler] serves any requests, so the guest
  /// page assets are available synchronously from memory.
  Future<void> primeAssets() async {
    for (final path in const [
      'assets/web/index.html',
      'assets/web/app.js',
      'assets/web/style.css',
    ]) {
      _assetCache[path] = await rootBundle.loadString(path);
    }
    for (final name in _fontFiles) {
      final data = await rootBundle.load('assets/web/fonts/$name');
      _binaryCache['fonts/$name'] =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    }
    final favicon = await rootBundle.load('assets/web/favicon.png');
    _binaryCache['favicon.png'] =
        favicon.buffer.asUint8List(favicon.offsetInBytes, favicon.lengthInBytes);
  }

  Handler get handler {
    final wsHandler = webSocketHandler(_handleGuestConnected);

    return (Request request) async {
      final path = request.url.path;

      if (path == 'ws') {
        return wsHandler(request);
      }
      if (path.isEmpty || path == 'index.html') {
        return Response.ok(
          _assetCache['assets/web/index.html'],
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }
      if (path == 'app.js') {
        return Response.ok(
          _assetCache['assets/web/app.js'],
          headers: {'content-type': 'application/javascript; charset=utf-8'},
        );
      }
      if (path == 'style.css') {
        return Response.ok(
          _assetCache['assets/web/style.css'],
          headers: {'content-type': 'text/css; charset=utf-8'},
        );
      }
      if (path.startsWith('fonts/')) {
        final bytes = _binaryCache[path];
        if (bytes == null) return Response.notFound('not found');
        return Response.ok(
          bytes,
          headers: {'content-type': 'font/woff2', 'cache-control': 'max-age=31536000'},
        );
      }
      if (path == 'favicon.png') {
        final bytes = _binaryCache['favicon.png'];
        if (bytes == null) return Response.notFound('not found');
        return Response.ok(
          bytes,
          headers: {'content-type': 'image/png', 'cache-control': 'max-age=31536000'},
        );
      }
      if (path.startsWith('audio/')) {
        return _serveAudio(path.substring('audio/'.length));
      }
      return Response.notFound('not found');
    };
  }

  Response _serveAudio(String id) {
    SessionTrack? match;
    for (final t in queue) {
      if (t.id == id) {
        match = t;
        break;
      }
    }
    if (match == null) {
      return Response.notFound('no such track');
    }
    final length = match.file.lengthSync();
    return Response.ok(
      match.file.openRead(),
      headers: {
        'content-type': match.mimeType,
        'content-length': '$length',
      },
    );
  }
}
