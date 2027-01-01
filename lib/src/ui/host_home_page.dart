import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

import '../android/keep_alive.dart';
import '../audio/host_player.dart';
import '../audio/session_track.dart';
import '../network/local_ip.dart';
import '../server/guest.dart';
import '../server/session_server.dart';

const int kServerPort = 8642;

class HostHomePage extends StatefulWidget {
  const HostHomePage({super.key});

  @override
  State<HostHomePage> createState() => _HostHomePageState();
}

class _HostHomePageState extends State<HostHomePage> {
  late final SessionServer _sessionServer;
  final HostPlayer _hostPlayer = HostPlayer();
  HttpServer? _httpServer;
  String? _localIp;
  List<Guest> _guests = const [];
  bool _starting = true;
  String? _error;

  Duration _position = Duration.zero;
  Duration? _duration;
  bool _seeking = false;

  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration?>? _durationSub;
  StreamSubscription<void>? _completedSub;

  @override
  void initState() {
    super.initState();
    _sessionServer = SessionServer(
      onStateChanged: (state) {
        _hostPlayer.applyState(state);
        if (mounted) setState(() {});
        _updateNotification();
      },
      onGuestsChanged: (guests) {
        if (mounted) setState(() => _guests = guests);
        _updateNotification();
      },
    );
    _positionSub = _hostPlayer.positionStream.listen((pos) {
      if (!_seeking && mounted) setState(() => _position = pos);
    });
    _durationSub = _hostPlayer.durationStream.listen((dur) {
      if (mounted) setState(() => _duration = dur);
    });
    _completedSub = _hostPlayer.onCompleted.listen((_) {
      _sessionServer.next();
    });
    _start();
  }

  Future<void> _start() async {
    try {
      await Permission.audio.request();
    } catch (_) {
      // Not applicable on this platform/version — file_picker will still
      // prompt if it needs to.
    }

    await _sessionServer.primeAssets();

    final server = await shelf_io.serve(
      _sessionServer.handler,
      InternetAddress.anyIPv4,
      kServerPort,
    );

    final ip = await getLocalWifiIp();

    await HostingKeepAlive.start();

    if (!mounted) return;
    setState(() {
      _httpServer = server;
      _localIp = ip;
      _starting = false;
    });
  }

  void _updateNotification() {
    final track = _sessionServer.track;
    final text = track == null
        ? 'در انتظار انتخاب آهنگ'
        : '${_sessionServer.isPlaying ? "در حال پخش" : "مکث"}: ${track.title} · ${_guests.length} میهمان';
    HostingKeepAlive.updateNotification(text);
  }

  Future<void> _addTracks() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.audio,
      allowMultiple: true,
    );
    if (result == null) return;

    final tracks = [
      for (final f in result.files)
        if (f.path != null)
          SessionTrack(
            id: '${DateTime.now().microsecondsSinceEpoch}_${f.name}',
            title: f.name,
            file: File(f.path!),
          ),
    ];
    _sessionServer.addTracks(tracks);
  }

  @override
  void dispose() {
    _positionSub?.cancel();
    _durationSub?.cancel();
    _completedSub?.cancel();
    _hostPlayer.dispose();
    _httpServer?.close(force: true);
    HostingKeepAlive.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final joinUrl = _localIp == null ? null : 'http://$_localIp:$kServerPort/';

    return Scaffold(
      appBar: AppBar(title: const Text('گوش')),
      body: SafeArea(
        child: _starting
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(child: Text(_error!))
                : ListView(
                    padding: const EdgeInsets.all(24),
                    children: [
                      _buildJoinCard(joinUrl),
                      const SizedBox(height: 24),
                      _buildPlayerCard(),
                      const SizedBox(height: 24),
                      _buildQueueCard(),
                    ],
                  ),
      ),
    );
  }

  Widget _buildJoinCard(String? joinUrl) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            if (joinUrl == null)
              const Text(
                'به وای‌فای یا هات‌اسپات مشترک وصل شوید تا آدرس اتصال نمایش داده شود.',
                textAlign: TextAlign.center,
              )
            else ...[
              QrImageView(data: joinUrl, size: 200),
              const SizedBox(height: 12),
              SelectableText(joinUrl, textAlign: TextAlign.center),
            ],
            const SizedBox(height: 16),
            _buildGuestList(),
          ],
        ),
      ),
    );
  }

  Widget _buildGuestList() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            _guests.isEmpty ? 'هنوز میهمانی وصل نشده' : 'میهمانان آنلاین (${_guests.length})',
            style: Theme.of(context)
                .textTheme
                .labelLarge
                ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
        if (_guests.isNotEmpty) ...[
          const SizedBox(height: 8),
          ..._guests.map(
            (g) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: g.listening ? Colors.greenAccent : Colors.amber,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text(g.name)),
                  Text(
                    g.listening ? 'در حال گوش دادن' : 'روی صفحه (صدا خاموش)',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPlayerCard() {
    final track = _sessionServer.track;
    final durationMs = _duration?.inMilliseconds ?? 0;
    final positionMs = _position.inMilliseconds.clamp(0, durationMs == 0 ? 1 : durationMs);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Text(
              track?.title ?? 'آهنگی در صف نیست',
              style: Theme.of(context).textTheme.titleMedium,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 8),
            Slider(
              value: durationMs == 0 ? 0 : positionMs.toDouble(),
              max: durationMs == 0 ? 1 : durationMs.toDouble(),
              onChangeStart: track == null ? null : (_) => _seeking = true,
              onChanged: track == null
                  ? null
                  : (value) => setState(() => _position = Duration(milliseconds: value.round())),
              onChangeEnd: track == null
                  ? null
                  : (value) {
                      _seeking = false;
                      _sessionServer.seek(value.round());
                    },
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(_formatDuration(_position)),
                  Text(_formatDuration(_duration ?? Duration.zero)),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  iconSize: 32,
                  onPressed: track == null ? null : _sessionServer.previous,
                  icon: const Icon(Icons.skip_previous),
                ),
                IconButton(
                  iconSize: 48,
                  onPressed: track == null
                      ? null
                      : () {
                          _sessionServer.isPlaying
                              ? _sessionServer.pause()
                              : _sessionServer.play();
                        },
                  icon: Icon(
                    _sessionServer.isPlaying ? Icons.pause_circle : Icons.play_circle,
                  ),
                ),
                IconButton(
                  iconSize: 32,
                  onPressed: track == null ? null : _sessionServer.next,
                  icon: const Icon(Icons.skip_next),
                ),
              ],
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _addTracks,
              icon: const Icon(Icons.library_music),
              label: const Text('افزودن آهنگ به صف'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQueueCard() {
    final queue = _sessionServer.queue;
    if (queue.isEmpty) {
      return const SizedBox.shrink();
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text('صف پخش'),
              ),
            ),
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: queue.length,
              onReorderItem: _sessionServer.reorder,
              itemBuilder: (context, index) {
                final t = queue[index];
                final isCurrent = index == _sessionServer.currentIndex;
                return ListTile(
                  key: ValueKey(t.id),
                  leading: Icon(
                    isCurrent
                        ? (_sessionServer.isPlaying ? Icons.volume_up : Icons.pause_circle_outline)
                        : Icons.music_note_outlined,
                  ),
                  title: Text(
                    t.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: isCurrent
                        ? TextStyle(
                            color: Theme.of(context).colorScheme.primary,
                            fontWeight: FontWeight.bold,
                          )
                        : null,
                  ),
                  onTap: () => _sessionServer.playAt(index),
                  trailing: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => _sessionServer.removeAt(index),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

String _formatDuration(Duration d) {
  final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}
