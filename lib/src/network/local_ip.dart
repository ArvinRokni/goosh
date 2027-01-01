import 'package:network_info_plus/network_info_plus.dart';

/// Best-effort local IPv4 address of this device on the current Wi-Fi/hotspot
/// network — the address guests should point their browser at.
Future<String?> getLocalWifiIp() async {
  try {
    return await NetworkInfo().getWifiIP();
  } catch (_) {
    return null;
  }
}
