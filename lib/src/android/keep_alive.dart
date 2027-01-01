import 'dart:io';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Keeps the hosting session alive while the app is backgrounded or the
/// screen turns off. On Android this means:
///  - a wake lock, so the screen (and CPU) doesn't sleep, and
///  - a foreground service with a persistent notification, so the OS
///    doesn't freeze the process's networking once it's not in the
///    foreground — which is what was silently dropping guests' WebSocket
///    connections.
/// A no-op everywhere else (desktop platforms don't need this).
class HostingKeepAlive {
  static bool _initialized = false;

  static Future<void> start() async {
    if (!Platform.isAndroid) return;

    await WakelockPlus.enable();

    if (!_initialized) {
      FlutterForegroundTask.init(
        androidNotificationOptions: AndroidNotificationOptions(
          channelId: 'goosh_hosting',
          channelName: 'میزبانی گوش',
          channelDescription: 'پخش مشترک گوش در حال اجراست.',
          channelImportance: NotificationChannelImportance.LOW,
          priority: NotificationPriority.LOW,
        ),
        iosNotificationOptions: const IOSNotificationOptions(),
        foregroundTaskOptions: ForegroundTaskOptions(
          eventAction: ForegroundTaskEventAction.nothing(),
          allowWakeLock: true,
        ),
      );
      _initialized = true;
    }

    try {
      if (await FlutterForegroundTask.checkNotificationPermission() !=
          NotificationPermission.granted) {
        await FlutterForegroundTask.requestNotificationPermission();
      }
    } catch (_) {
      // Older Android versions don't need this permission at all.
    }

    if (!await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.startService(
        notificationTitle: 'گوش در حال اجراست',
        notificationText: 'پخش مشترک فعال است',
      );
    }
  }

  static Future<void> updateNotification(String text) async {
    if (!Platform.isAndroid) return;
    if (!await FlutterForegroundTask.isRunningService) return;
    await FlutterForegroundTask.updateService(
      notificationTitle: 'گوش در حال اجراست',
      notificationText: text,
    );
  }

  static Future<void> stop() async {
    if (!Platform.isAndroid) return;
    await WakelockPlus.disable();
    await FlutterForegroundTask.stopService();
  }
}
