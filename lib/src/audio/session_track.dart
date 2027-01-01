import 'dart:io';

/// A track currently being served/played in a session.
class SessionTrack {
  SessionTrack({required this.id, required this.title, required this.file});

  final String id;
  final String title;
  final File file;

  String get mimeType {
    final ext = file.path.split('.').last.toLowerCase();
    switch (ext) {
      case 'mp3':
        return 'audio/mpeg';
      case 'm4a':
      case 'aac':
        return 'audio/mp4';
      case 'wav':
        return 'audio/wav';
      case 'flac':
        return 'audio/flac';
      case 'ogg':
        return 'audio/ogg';
      default:
        return 'application/octet-stream';
    }
  }
}
