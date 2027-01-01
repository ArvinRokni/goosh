/// A currently-connected listener on the shared session's WebSocket.
class Guest {
  Guest({required this.id, required this.name, this.listening = false});

  final String id;
  final String name;

  /// Whether this guest has tapped "enable sound" and is actively decoding
  /// and playing audio — vs. just having the page open (e.g. right after
  /// scanning the QR code, before browsers allow audio to start).
  final bool listening;

  Guest copyWith({bool? listening}) =>
      Guest(id: id, name: name, listening: listening ?? this.listening);
}
